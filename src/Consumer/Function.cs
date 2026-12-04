using System.Text.Json;
using Amazon.DynamoDBv2;
using Amazon.Lambda.Core;
using Amazon.Lambda.SQSEvents;
using SolacePlayground.Contracts;

[assembly: LambdaSerializer(typeof(Amazon.Lambda.Serialization.SystemTextJson.DefaultLambdaJsonSerializer))]

namespace SolacePlayground.Consumer;

/// <summary>
/// SQS -> DynamoDB. Each record is validated and persisted independently; only failed record ids are
/// returned (ReportBatchItemFailures). A successful conditional write is the business completion
/// boundary; an identical duplicate is a success, a conflicting payload under the same id is a failure.
/// </summary>
public sealed class Function
{
    private readonly IEventStore _store;

    // Lambda entry: real DynamoDB store (client reused across warm invocations).
    public Function() : this(new DynamoEventStore(new AmazonDynamoDBClient(),
        Environment.GetEnvironmentVariable("TABLE_NAME") ?? throw new InvalidOperationException("TABLE_NAME not set"),
        TimeSpan.FromDays(int.TryParse(Environment.GetEnvironmentVariable("RETENTION_DAYS"), out var d) ? d : 30))) { }

    internal Function(IEventStore store) => _store = store;

    public async Task<SQSBatchResponse> Handler(SQSEvent sqsEvent, ILambdaContext context)
    {
        var failures = new List<SQSBatchResponse.BatchItemFailure>();
        foreach (var record in sqsEvent.Records)
        {
            if (!await ProcessAsync(record, context))
                failures.Add(new SQSBatchResponse.BatchItemFailure { ItemIdentifier = record.MessageId });
        }
        return new SQSBatchResponse { BatchItemFailures = failures };
    }

    internal async Task<bool> ProcessAsync(SQSEvent.SQSMessage record, ILambdaContext context)
    {
        var started = DateTimeOffset.UtcNow;
        var parsed = EventValidator.Parse(record.Body);
        if (!parsed.IsValid)
        {
            Log(context, "invalid", null, record, started, string.Join("; ", parsed.Errors));
            return false; // retried, then redriven to the SQS DLQ after maxReceiveCount
        }

        var e = parsed.Event!;
        long.TryParse(record.Attributes?.GetValueOrDefault("SentTimestamp"), out var sqsSentMs);
        var item = new ProcessedEvent(
            e.EventId.ToString(), e.CorrelationId.ToString(), e.Data.Text,
            e.OccurredAt.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'"), e.OccurredAt.ToUnixTimeMilliseconds(),
            sqsSentMs, started.ToUnixTimeMilliseconds(), e.PayloadHash(), record.MessageId);

        try
        {
            var outcome = await _store.PutIfAbsentAsync(item);
            Log(context, outcome.ToString().ToLowerInvariant(), e, record, started);
            return outcome != PutOutcome.Conflict; // conflict = same id, different payload: investigate
        }
        catch (Exception ex)
        {
            Log(context, "store_error", e, record, started, ex.GetType().Name);
            return false;
        }
    }

    private static void Log(ILambdaContext ctx, string outcome, MessageSubmittedEvent? e, SQSEvent.SQSMessage r,
                            DateTimeOffset started, string? error = null) =>
        ctx.Logger.LogInformation(JsonSerializer.Serialize(new
        {
            component = "consumer", outcome, eventId = e?.EventId, correlationId = e?.CorrelationId,
            sqsMessageId = r.MessageId, receiveCount = r.Attributes?.GetValueOrDefault("ApproximateReceiveCount"),
            durationMs = (int)(DateTimeOffset.UtcNow - started).TotalMilliseconds,
            occurredToProcessedMs = e is null ? (long?)null : started.ToUnixTimeMilliseconds() - e.OccurredAt.ToUnixTimeMilliseconds(),
            error,
        }));
}
