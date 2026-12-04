using Amazon.DynamoDBv2;
using Amazon.DynamoDBv2.Model;

namespace SolacePlayground.Consumer;

public enum PutOutcome { Inserted, Duplicate, Conflict }

public sealed record ProcessedEvent(
    string EventId, string CorrelationId, string Text, string OccurredAt, long OccurredAtMs,
    long SqsSentMs, long ProcessedAtMs, string PayloadHash, string SqsMessageId);

public interface IEventStore
{
    /// <summary>Writes the event only if its eventId is new. Business completion boundary.</summary>
    Task<PutOutcome> PutIfAbsentAsync(ProcessedEvent e, CancellationToken ct = default);
}

public sealed class DynamoEventStore(IAmazonDynamoDB db, string table, TimeSpan retention) : IEventStore
{
    public async Task<PutOutcome> PutIfAbsentAsync(ProcessedEvent e, CancellationToken ct = default)
    {
        try
        {
            await db.PutItemAsync(new PutItemRequest
            {
                TableName = table,
                ConditionExpression = "attribute_not_exists(eventId)",
                Item = new Dictionary<string, AttributeValue>
                {
                    ["eventId"] = new() { S = e.EventId },
                    ["correlationId"] = new() { S = e.CorrelationId },
                    ["text"] = new() { S = e.Text },
                    ["occurredAt"] = new() { S = e.OccurredAt },
                    ["occurredAtMs"] = new() { N = e.OccurredAtMs.ToString() },
                    ["sqsSentMs"] = new() { N = e.SqsSentMs.ToString() },
                    ["processedAtMs"] = new() { N = e.ProcessedAtMs.ToString() },
                    ["status"] = new() { S = "processed" },
                    ["payloadHash"] = new() { S = e.PayloadHash },
                    ["sqsMessageId"] = new() { S = e.SqsMessageId },
                    ["expiresAt"] = new() { N = DateTimeOffset.UtcNow.Add(retention).ToUnixTimeSeconds().ToString() },
                },
            }, ct);
            return PutOutcome.Inserted;
        }
        catch (ConditionalCheckFailedException)
        {
            var existing = await db.GetItemAsync(new GetItemRequest
            {
                TableName = table, ConsistentRead = true, ProjectionExpression = "payloadHash",
                Key = new Dictionary<string, AttributeValue> { ["eventId"] = new() { S = e.EventId } },
            }, ct);
            return existing.Item is { } item && item.TryGetValue("payloadHash", out var h) && h.S == e.PayloadHash
                ? PutOutcome.Duplicate
                : PutOutcome.Conflict;
        }
    }
}
