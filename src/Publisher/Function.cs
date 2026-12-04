using System.Diagnostics;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using Amazon.Lambda.Core;
using SolacePlayground.Contracts;

[assembly: LambdaSerializer(typeof(Amazon.Lambda.Serialization.SystemTextJson.DefaultLambdaJsonSerializer))]

namespace SolacePlayground.Publisher;

public sealed record PublishRequest([property: JsonPropertyName("text")] string? Text,
                                    [property: JsonPropertyName("eventId")] Guid? EventId = null);

public sealed record PublishResponse(
    [property: JsonPropertyName("statusCode")] int StatusCode,
    [property: JsonPropertyName("eventId")] Guid? EventId = null,
    [property: JsonPropertyName("correlationId")] Guid? CorrelationId = null,
    [property: JsonPropertyName("occurredAt")] string? OccurredAt = null,
    [property: JsonPropertyName("brokerAckMs")] long? BrokerAckMs = null,
    [property: JsonPropertyName("error")] string? Error = null);

/// <summary>
/// Publishes a guaranteed (persistent, DMQ-eligible) event to Solace via REST messaging (D-015).
/// 202 = broker spooled the event (accepted, NOT processed). 400 = invalid input.
/// 503 = broker rejected / unreachable / timed out; a timeout is uncertain and may still deliver.
/// </summary>
public sealed class Function
{
    // Reused across warm invocations; timeout well below the Lambda timeout.
    private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromSeconds(5) };
    private static readonly string BrokerUrl = Required("BROKER_REST_URL");   // e.g. http://10.40.0.45:9000
    private static readonly string Topic = Environment.GetEnvironmentVariable("TOPIC") ?? Topics.MessageSubmittedV1;
    private static readonly AuthenticationHeaderValue Auth = new("Basic", Convert.ToBase64String(
        Encoding.UTF8.GetBytes($"{Required("BROKER_USERNAME")}:{Required("BROKER_PASSWORD")}")));

    public async Task<PublishResponse> Handler(PublishRequest request, ILambdaContext context)
    {
        var errors = EventValidator.ValidateText(request?.Text);
        if (errors.Count > 0)
            return Log(context, new PublishResponse(400, Error: string.Join("; ", errors)), "rejected");

        var evt = MessageSubmittedEvent.Create(request!.Text!, request.EventId);
        using var msg = new HttpRequestMessage(HttpMethod.Post, $"{BrokerUrl}/TOPIC/{Topic}")
        {
            Content = new StringContent(evt.ToJson(), Encoding.UTF8, "application/json"),
        };
        msg.Headers.Authorization = Auth;
        msg.Headers.Add("Solace-Delivery-Mode", "persistent");   // 200 only after the broker spools it
        msg.Headers.Add("Solace-DMQ-Eligible", "true");          // D-010: dead-letter, never discard

        var sw = Stopwatch.StartNew();
        try
        {
            using var resp = await Http.SendAsync(msg);
            sw.Stop();
            if (resp.IsSuccessStatusCode)
                return Log(context, new PublishResponse(202, evt.EventId, evt.CorrelationId,
                    evt.OccurredAt.UtcDateTime.ToString("O"), sw.ElapsedMilliseconds), "accepted", evt);
            var body = await resp.Content.ReadAsStringAsync();
            return Log(context, new PublishResponse(503, evt.EventId, evt.CorrelationId,
                Error: $"broker HTTP {(int)resp.StatusCode}: {Truncate(body)}"), "broker_rejected", evt);
        }
        catch (Exception ex) when (ex is HttpRequestException or TaskCanceledException)
        {
            // Timeout = uncertain acknowledgement: the event may still be delivered.
            return Log(context, new PublishResponse(503, evt.EventId, evt.CorrelationId,
                Error: $"broker unreachable or timed out ({ex.GetType().Name}); delivery uncertain"), "uncertain", evt);
        }
    }

    private static PublishResponse Log(ILambdaContext ctx, PublishResponse r, string outcome, MessageSubmittedEvent? e = null)
    {
        // Structured JSON log; never logs credentials or the message text.
        ctx.Logger.LogInformation(JsonSerializer.Serialize(new
        {
            component = "publisher", outcome, statusCode = r.StatusCode, eventId = e?.EventId,
            correlationId = e?.CorrelationId, brokerAckMs = r.BrokerAckMs, error = r.Error,
        }));
        return r;
    }

    private static string Required(string name) =>
        Environment.GetEnvironmentVariable(name) is { Length: > 0 } v ? v : throw new InvalidOperationException($"{name} not set");

    private static string Truncate(string s) => s.Length <= 200 ? s : s[..200];
}
