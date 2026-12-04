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
    [property: JsonPropertyName("occurredAt"), JsonConverter(typeof(UtcMillisecondsConverter))] DateTimeOffset OccurredAt,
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
        var t = (now ?? DateTimeOffset.UtcNow).ToUniversalTime();
        t = new DateTimeOffset(t.Ticks - t.Ticks % TimeSpan.TicksPerMillisecond, TimeSpan.Zero); // ms precision
        return new(id, Type, Version, id, t, new MessageData(text));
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

/// <summary>Writes UTC timestamps as yyyy-MM-ddTHH:mm:ss.fffZ (schema requires a trailing Z); reads any ISO-8601.</summary>
public sealed class UtcMillisecondsConverter : JsonConverter<DateTimeOffset>
{
    public override DateTimeOffset Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
        => DateTimeOffset.Parse(reader.GetString()!, System.Globalization.CultureInfo.InvariantCulture, System.Globalization.DateTimeStyles.RoundtripKind);

    public override void Write(Utf8JsonWriter writer, DateTimeOffset value, JsonSerializerOptions options)
        => writer.WriteStringValue(value.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", System.Globalization.CultureInfo.InvariantCulture));
}

public static class Topics
{
    public const string MessageSubmittedV1 = "demo/message/submitted/v1";
    public const string ProcessingQueue = "demo.processing.v1";
    public const string AuditQueue = "demo.audit.v1";
}
