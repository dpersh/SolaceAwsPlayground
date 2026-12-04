using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace SolacePlayground.Contracts;

/// <summary>Event published to <see cref="Topics.MessageSubmittedV1"/>. See schema/message-submitted.v1.schema.json.</summary>
public sealed record MessageSubmittedEvent(
    [property: JsonPropertyName("eventId")] Guid EventId,
    [property: JsonPropertyName("eventType")] string EventType,
    [property: JsonPropertyName("schemaVersion")] int SchemaVersion,
    [property: JsonPropertyName("correlationId")] Guid CorrelationId,
    [property: JsonPropertyName("occurredAt")] DateTimeOffset OccurredAt,
    [property: JsonPropertyName("data")] MessageData Data)
{
    public const string Type = "demo.message.submitted";
    public const int Version = 1;
    public const int MaxTextLength = 1000;

    public static readonly JsonSerializerOptions JsonOptions = new()
    {
        // Preserve Unicode, &, + exactly (no \uXXXX escaping) so text survives every hop byte-for-byte.
        Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
    };

    public static MessageSubmittedEvent Create(string text, Guid? eventId = null, DateTimeOffset? now = null)
    {
        var id = eventId ?? Guid.NewGuid();
        return new(id, Type, Version, id, (now ?? DateTimeOffset.UtcNow).ToUniversalTime(), new MessageData(text));
    }

    public string ToJson() => JsonSerializer.Serialize(this, JsonOptions);

    /// <summary>Stable hash of the business payload, used to detect conflicting duplicates under the same eventId.</summary>
    public string PayloadHash()
    {
        var canonical = $"{EventId:D}\n{EventType}\n{SchemaVersion}\n{CorrelationId:D}\n{OccurredAt.UtcDateTime:O}\n{Data.Text}";
        return Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(canonical)));
    }
}

public sealed record MessageData([property: JsonPropertyName("text")] string Text);

public static class Topics
{
    public const string MessageSubmittedV1 = "demo/message/submitted/v1";
    public const string ProcessingQueue = "demo.processing.v1";
    public const string AuditQueue = "demo.audit.v1";
}
