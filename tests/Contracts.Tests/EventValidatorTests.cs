using SolacePlayground.Contracts;

namespace Contracts.Tests;

public class EventValidatorTests
{
    private static readonly DateTimeOffset Fixed = new(2026, 12, 3, 18, 0, 0, TimeSpan.Zero);

    [Fact]
    public void Plan_sample_event_is_valid()
    {
        const string json = """
        {"eventId":"9b8f2631-81d1-4a52-a180-8c81c09e0912","eventType":"demo.message.submitted","schemaVersion":1,
         "correlationId":"9b8f2631-81d1-4a52-a180-8c81c09e0912","occurredAt":"2026-12-03T18:00:00Z",
         "data":{"text":"Hello from Solace"}}
        """;
        var r = EventValidator.Parse(json);
        Assert.True(r.IsValid, string.Join("; ", r.Errors));
        Assert.Equal("Hello from Solace", r.Event!.Data.Text);
    }

    [Theory]
    [InlineData("héllo 🌍 ünïcödé")]
    [InlineData("a & b + c = d")]
    [InlineData("line1\nline2\r\nline3")]
    [InlineData("<script>alert(1)</script> \"quoted\"")]
    public void Round_trip_preserves_text_exactly(string text)
    {
        var evt = MessageSubmittedEvent.Create(text, now: Fixed);
        var r = EventValidator.Parse(evt.ToJson());
        Assert.True(r.IsValid, string.Join("; ", r.Errors));
        Assert.Equal(text, r.Event!.Data.Text);
        Assert.Equal(evt.EventId, r.Event.EventId);
        Assert.Equal(evt.PayloadHash(), r.Event.PayloadHash());
    }

    [Fact]
    public void Serialized_json_does_not_escape_ampersand_or_plus()
    {
        var json = MessageSubmittedEvent.Create("a & b + c", now: Fixed).ToJson();
        Assert.Contains("a & b + c", json);
    }

    [Theory]
    [InlineData(null)]
    [InlineData("")]
    [InlineData("   ")]
    [InlineData("{not json")]
    [InlineData("""{"eventId":"9b8f2631-81d1-4a52-a180-8c81c09e0912"}""")]
    [InlineData("""{"eventId":"9b8f2631-81d1-4a52-a180-8c81c09e0912","eventType":"other","schemaVersion":1,"correlationId":"9b8f2631-81d1-4a52-a180-8c81c09e0912","occurredAt":"2026-12-03T18:00:00Z","data":{"text":"x"}}""")]
    [InlineData("""{"eventId":"9b8f2631-81d1-4a52-a180-8c81c09e0912","eventType":"demo.message.submitted","schemaVersion":1,"correlationId":"9b8f2631-81d1-4a52-a180-8c81c09e0912","occurredAt":"2026-12-03T18:00:00+02:00","data":{"text":"x"}}""")]
    [InlineData("""{"eventId":"9b8f2631-81d1-4a52-a180-8c81c09e0912","eventType":"demo.message.submitted","schemaVersion":1,"correlationId":"9b8f2631-81d1-4a52-a180-8c81c09e0912","occurredAt":"2026-12-03T18:00:00Z","data":{"text":"   "}}""")]
    public void Invalid_bodies_are_rejected_without_throwing(string? body)
    {
        var r = EventValidator.Parse(body);
        Assert.False(r.IsValid);
        Assert.NotEmpty(r.Errors);
    }

    [Fact]
    public void Text_length_limit_is_enforced()
    {
        Assert.Empty(EventValidator.ValidateText(new string('x', 1000)));
        Assert.NotEmpty(EventValidator.ValidateText(new string('x', 1001)));
    }

    [Fact]
    public void Conflicting_payload_under_same_id_has_different_hash()
    {
        var id = Guid.NewGuid();
        var a = MessageSubmittedEvent.Create("one", id, Fixed);
        var b = MessageSubmittedEvent.Create("two", id, Fixed);
        Assert.NotEqual(a.PayloadHash(), b.PayloadHash());
        Assert.Equal(a.PayloadHash(), MessageSubmittedEvent.Create("one", id, Fixed).PayloadHash());
    }
}
