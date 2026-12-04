using Amazon.Lambda.SQSEvents;
using Amazon.Lambda.TestUtilities;
using SolacePlayground.Consumer;
using SolacePlayground.Contracts;

namespace Consumer.Tests;

internal sealed class InMemoryStore : IEventStore
{
    public readonly Dictionary<string, ProcessedEvent> Items = new();
    public bool Throw { get; set; }

    public Task<PutOutcome> PutIfAbsentAsync(ProcessedEvent e, CancellationToken ct = default)
    {
        if (Throw) throw new InvalidOperationException("store down");
        if (Items.TryGetValue(e.EventId, out var existing))
            return Task.FromResult(existing.PayloadHash == e.PayloadHash ? PutOutcome.Duplicate : PutOutcome.Conflict);
        Items[e.EventId] = e;
        return Task.FromResult(PutOutcome.Inserted);
    }
}

public class ConsumerTests
{
    private static readonly DateTimeOffset T = new(2026, 12, 4, 8, 0, 0, 123, TimeSpan.Zero);

    private static SQSEvent.SQSMessage Msg(string body, string id = "m1") => new()
    {
        MessageId = id, Body = body,
        Attributes = new Dictionary<string, string> { ["SentTimestamp"] = "1796371200500", ["ApproximateReceiveCount"] = "1" },
    };

    private static string Evt(string text, Guid? id = null) => MessageSubmittedEvent.Create(text, id, T).ToJson();

    [Fact]
    public async Task Valid_event_is_persisted_with_latency_fields()
    {
        var store = new InMemoryStore();
        var r = await new Function(store).Handler(new SQSEvent { Records = [Msg(Evt("hello"))] }, new TestLambdaContext());
        Assert.Empty(r.BatchItemFailures);
        var item = Assert.Single(store.Items.Values);
        Assert.Equal("hello", item.Text);
        Assert.Equal("2026-12-04T08:00:00.123Z", item.OccurredAt);
        Assert.Equal(T.ToUnixTimeMilliseconds(), item.OccurredAtMs);
        Assert.Equal(1796371200500, item.SqsSentMs);
        Assert.Equal("m1", item.SqsMessageId);
    }

    [Theory]
    [InlineData("{not json")]
    [InlineData("{\"probe\":true}")]
    [InlineData("")]
    public async Task Invalid_records_are_reported_as_failures_and_not_stored(string body)
    {
        var store = new InMemoryStore();
        var r = await new Function(store).Handler(new SQSEvent { Records = [Msg(body, "bad")] }, new TestLambdaContext());
        Assert.Equal("bad", Assert.Single(r.BatchItemFailures).ItemIdentifier);
        Assert.Empty(store.Items);
    }

    [Fact]
    public async Task Identical_duplicate_is_success_and_stored_once()
    {
        var store = new InMemoryStore();
        var id = Guid.NewGuid();
        var f = new Function(store);
        var r = await f.Handler(new SQSEvent { Records = [Msg(Evt("dup", id), "a"), Msg(Evt("dup", id), "b")] }, new TestLambdaContext());
        Assert.Empty(r.BatchItemFailures);
        Assert.Single(store.Items);
    }

    [Fact]
    public async Task Conflicting_payload_under_same_id_fails_only_that_record()
    {
        var store = new InMemoryStore();
        var id = Guid.NewGuid();
        var r = await new Function(store).Handler(
            new SQSEvent { Records = [Msg(Evt("one", id), "a"), Msg(Evt("two", id), "b")] }, new TestLambdaContext());
        Assert.Equal("b", Assert.Single(r.BatchItemFailures).ItemIdentifier);
        Assert.Equal("one", store.Items[id.ToString()].Text);
    }

    [Fact]
    public async Task Partial_batch_reports_only_failed_records()
    {
        var store = new InMemoryStore();
        var r = await new Function(store).Handler(new SQSEvent
        {
            Records = [Msg(Evt("ok1"), "1"), Msg("{bad", "2"), Msg(Evt("ok2"), "3"), Msg("{\"x\":1}", "4")],
        }, new TestLambdaContext());
        Assert.Equal(["2", "4"], r.BatchItemFailures.Select(f => f.ItemIdentifier).ToArray());
        Assert.Equal(2, store.Items.Count);
    }

    [Fact]
    public async Task Store_failure_is_a_retryable_failure()
    {
        var store = new InMemoryStore { Throw = true };
        var r = await new Function(store).Handler(new SQSEvent { Records = [Msg(Evt("x"), "z")] }, new TestLambdaContext());
        Assert.Equal("z", Assert.Single(r.BatchItemFailures).ItemIdentifier);
    }
}
