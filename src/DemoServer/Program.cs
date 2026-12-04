// Local demo server (D-015). Serves web/publisher.html + web/observer.html and calls AWS with the
// operator's own signed-in credentials (aws login; AWSSDK.Signin). Bound to localhost only; nothing is
// exposed publicly and no AWS credentials ever reach the browser.
using System.Diagnostics;
using System.Text;
using System.Text.Json;
using Amazon;
using Amazon.DynamoDBv2;
using Amazon.DynamoDBv2.Model;
using Amazon.Lambda;
using Amazon.Lambda.Model;
using Microsoft.Extensions.FileProviders;

var builder = WebApplication.CreateBuilder(args);
builder.WebHost.UseUrls("http://localhost:5080");

var cfg = builder.Configuration.GetSection("Demo");
var region = RegionEndpoint.GetBySystemName(cfg["Region"] ?? "us-east-2");
var publisherFunction = cfg["PublisherFunction"]!;
var tableName = cfg["TableName"]!;
builder.Services.AddSingleton<IAmazonLambda>(_ => new AmazonLambdaClient(region));
builder.Services.AddSingleton<IAmazonDynamoDB>(_ => new AmazonDynamoDBClient(region));

var app = builder.Build();

// Static pages from <repo>/web
var webRoot = Path.GetFullPath(Path.Combine(builder.Environment.ContentRootPath, "..", "..", "web"));
var files = new PhysicalFileProvider(webRoot);
app.UseDefaultFiles(new DefaultFilesOptions { FileProvider = files, DefaultFileNames = ["publisher.html"] });
app.UseStaticFiles(new StaticFileOptions { FileProvider = files });

// POST /api/messages {"text": "..."} -> invoke publisher Lambda (202 accepted / 400 / 503)
app.MapPost("/api/messages", async (HttpRequest req, IAmazonLambda lambda) =>
{
    using var reader = new StreamReader(req.Body, Encoding.UTF8);
    var body = await reader.ReadToEndAsync();
    string? text;
    try { text = JsonDocument.Parse(body).RootElement.GetProperty("text").GetString(); }
    catch { return Results.Json(new { error = "body must be {\"text\": \"...\"}" }, statusCode: 400); }

    var sw = Stopwatch.StartNew();
    var resp = await lambda.InvokeAsync(new InvokeRequest
    {
        FunctionName = publisherFunction,
        Payload = JsonSerializer.Serialize(new { text }),
    });
    sw.Stop();
    var payload = Encoding.UTF8.GetString(resp.Payload.ToArray());
    if (!string.IsNullOrEmpty(resp.FunctionError))
        return Results.Json(new { error = $"publisher Lambda failed: {resp.FunctionError}", detail = payload }, statusCode: 502);

    var doc = JsonDocument.Parse(payload).RootElement;
    var status = doc.TryGetProperty("statusCode", out var s) ? s.GetInt32() : 502;
    return Results.Content(InjectInvokeMs(payload, sw.ElapsedMilliseconds), "application/json", Encoding.UTF8, status);
});

// GET /api/messages -> latest 50 processed events (bounded Scan: sandbox only, not production-scalable)
app.MapGet("/api/messages", async (IAmazonDynamoDB db) =>
{
    var items = new List<Dictionary<string, AttributeValue>>();
    Dictionary<string, AttributeValue>? start = null;
    do
    {
        var page = await db.ScanAsync(new ScanRequest
        {
            TableName = tableName, ExclusiveStartKey = start, Limit = 200,
            ProjectionExpression = "eventId, correlationId, #t, occurredAt, occurredAtMs, sqsSentMs, processedAtMs",
            ExpressionAttributeNames = new Dictionary<string, string> { ["#t"] = "text" },
        });
        items.AddRange(page.Items);
        start = page.LastEvaluatedKey is { Count: > 0 } k ? k : null;
    } while (start is not null && items.Count < 1000);

    long N(Dictionary<string, AttributeValue> i, string k) => i.TryGetValue(k, out var v) && long.TryParse(v.N, out var n) ? n : 0;
    var rows = items
        .Select(i => new
        {
            eventId = i["eventId"].S,
            correlationId = i.GetValueOrDefault("correlationId")?.S,
            text = i.GetValueOrDefault("text")?.S,
            occurredAt = i.GetValueOrDefault("occurredAt")?.S,
            processedAtMs = N(i, "processedAtMs"),
            solaceToSqsMs = N(i, "sqsSentMs") - N(i, "occurredAtMs"),
            sqsToLambdaMs = N(i, "processedAtMs") - N(i, "sqsSentMs"),
            totalMs = N(i, "processedAtMs") - N(i, "occurredAtMs"),
        })
        .OrderByDescending(r => r.processedAtMs)
        .Take(50);
    return Results.Json(new { items = rows, scanned = items.Count, at = DateTimeOffset.UtcNow });
});

app.Run();

static string InjectInvokeMs(string json, long ms)
{
    var node = System.Text.Json.Nodes.JsonNode.Parse(json)!.AsObject();
    node["lambdaInvokeMs"] = ms;
    return node.ToJsonString();
}
