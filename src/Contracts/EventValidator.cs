using System.Text.Json;

namespace SolacePlayground.Contracts;

public sealed record ValidationResult(bool IsValid, MessageSubmittedEvent? Event, IReadOnlyList<string> Errors)
{
    public static ValidationResult Fail(params string[] errors) => new(false, null, errors);
}

public static class EventValidator
{
    /// <summary>Validates input text for POST /messages.</summary>
    public static IReadOnlyList<string> ValidateText(string? text)
    {
        var errors = new List<string>();
        if (string.IsNullOrWhiteSpace(text)) errors.Add("text must be nonblank");
        else if (text.Length > MessageSubmittedEvent.MaxTextLength) errors.Add($"text must be at most {MessageSubmittedEvent.MaxTextLength} characters");
        return errors;
    }

    /// <summary>Parses and validates a raw event body (e.g. an SQS record body). Never throws.</summary>
    public static ValidationResult Parse(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return ValidationResult.Fail("body is empty");
        MessageSubmittedEvent? evt;
        try
        {
            evt = JsonSerializer.Deserialize<MessageSubmittedEvent>(json, MessageSubmittedEvent.JsonOptions);
        }
        catch (JsonException ex)
        {
            return ValidationResult.Fail($"malformed JSON: {ex.Message}");
        }
        if (evt is null) return ValidationResult.Fail("body is null");

        var errors = new List<string>();
        if (evt.EventId == Guid.Empty) errors.Add("eventId is required");
        if (evt.CorrelationId == Guid.Empty) errors.Add("correlationId is required");
        if (evt.EventType != MessageSubmittedEvent.Type) errors.Add($"eventType must be {MessageSubmittedEvent.Type}");
        if (evt.SchemaVersion != MessageSubmittedEvent.Version) errors.Add($"schemaVersion must be {MessageSubmittedEvent.Version}");
        if (evt.OccurredAt == default) errors.Add("occurredAt is required");
        else if (evt.OccurredAt.Offset != TimeSpan.Zero) errors.Add("occurredAt must be UTC");
        if (evt.Data is null) errors.Add("data is required");
        else errors.AddRange(ValidateText(evt.Data.Text));

        return errors.Count == 0 ? new(true, evt, errors) : new(false, null, errors);
    }
}
