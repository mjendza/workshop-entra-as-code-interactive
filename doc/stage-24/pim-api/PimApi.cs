#:sdk Microsoft.NET.Sdk.Web
#:property PublishAot=false
// =============================================================================
// Stage 24 PIM API - PIM for Groups over the Microsoft Graph REST API, ONE C# file (.NET 10).
//   dotnet run PimApi.cs               -> http://localhost:5088
// The caller sends a DELEGATED Microsoft Graph token (Authorization: Bearer ...);
// the API forwards it to Graph as-is. No MSAL, no secret, no app registration.
//   GET  /api/me          -> claims of the token (oid, upn, scp) - check your scopes first
//   GET  /api/eligible    -> my eligible group memberships/ownerships (what I CAN activate)
//   GET  /api/active      -> my active group memberships/ownerships (what is active NOW)
//   POST /api/activate    -> selfActivate   { "groupId": "...", "duration": "PT1H", "justification": "..." }
//   POST /api/deactivate  -> selfDeactivate { "groupId": "..." }
// Every Graph request and response is written to the console. Graph errors come
// back unchanged (status + body). The token is decoded, NOT validated - Graph validates it.
// =============================================================================
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

var builder = WebApplication.CreateBuilder(args);
builder.Logging.AddFilter("Microsoft", LogLevel.Warning); // console = Graph calls only
builder.Logging.AddFilter("Microsoft.Hosting.Lifetime", LogLevel.Information); // "Now listening on ..."
builder.WebHost.UseUrls(Environment.GetEnvironmentVariable("ASPNETCORE_URLS") ?? "http://localhost:5088");
var app = builder.Build();

const string Pim = "https://graph.microsoft.com/v1.0/identityGovernance/privilegedAccess/group";
var http = new HttpClient();
var json = new JsonSerializerOptions { WriteIndented = true, Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping }; // readable console

// Who am I? The oid is the principalId PIM needs for selfActivate / selfDeactivate.
app.MapGet("/api/me", (HttpRequest req) =>
    Claims(req) is { } claims
        ? Results.Json(new { oid = claims["oid"], upn = claims["upn"] ?? claims["unique_name"], scp = claims["scp"], aud = claims["aud"] }, json)
        : NoToken());

app.MapGet("/api/eligible", (HttpRequest req) =>
    Graph(req, HttpMethod.Get, $"{Pim}/eligibilityScheduleInstances/filterByCurrentUser(on='principal')"));

app.MapGet("/api/active", (HttpRequest req) =>
    Graph(req, HttpMethod.Get, $"{Pim}/assignmentScheduleInstances/filterByCurrentUser(on='principal')"));

app.MapPost("/api/activate", (HttpRequest req, PimRequest body) =>
    Request(req, body, "selfActivate", new JsonObject
    {
        ["startDateTime"] = DateTimeOffset.UtcNow.ToString("o"),
        ["expiration"] = new JsonObject { ["type"] = "afterDuration", ["duration"] = body.Duration ?? "PT1H" },
    }));

app.MapPost("/api/deactivate", (HttpRequest req, PimRequest body) =>
    Request(req, body, "selfDeactivate", null));

app.Run();

// ---------------------------------------------------------------------------
// selfActivate / selfDeactivate = POST assignmentScheduleRequests
// ---------------------------------------------------------------------------
async Task<IResult> Request(HttpRequest req, PimRequest body, string action, JsonObject? schedule)
{
    if (Claims(req)?["oid"]?.ToString() is not { } oid) return NoToken();
    if (string.IsNullOrWhiteSpace(body.GroupId)) return Results.BadRequest(new { error = "groupId is required (see GET /api/eligible)" });

    var graphBody = new JsonObject
    {
        ["accessId"] = body.AccessId ?? "member", // "member" or "owner"
        ["principalId"] = oid,                    // always the signed-in user, also when eligible via a group
        ["groupId"] = body.GroupId,
        ["action"] = action,
        ["justification"] = body.Justification ?? $"Stage 24 PIM API: {action}",
    };
    if (schedule is not null) graphBody["scheduleInfo"] = schedule; // selfDeactivate: no scheduleInfo, as in the docs' selfDeactivate examples
    return await Graph(req, HttpMethod.Post, $"{Pim}/assignmentScheduleRequests", graphBody);
}

// ---------------------------------------------------------------------------
// Graph call with the caller's token; logs both directions, returns Graph's answer
// ---------------------------------------------------------------------------
async Task<IResult> Graph(HttpRequest req, HttpMethod method, string url, JsonNode? body = null)
{
    if (Claims(req) is null) return NoToken();

    Console.WriteLine($"\n===== {DateTimeOffset.Now:HH:mm:ss} {method} {url}");
    using var msg = new HttpRequestMessage(method, url);
    msg.Headers.Authorization = AuthenticationHeaderValue.Parse(req.Headers.Authorization.ToString());
    if (body is not null)
    {
        Console.WriteLine(body.ToJsonString(json));
        msg.Content = new StringContent(body.ToJsonString(), Encoding.UTF8, "application/json");
    }

    using var res = await http.SendAsync(msg);
    var text = await res.Content.ReadAsStringAsync();
    string pretty;
    try { pretty = JsonNode.Parse(text)?.ToJsonString(json) ?? text; }
    catch (JsonException) { pretty = text; } // empty or not JSON (e.g. a gateway HTML page): pass it through
    Console.WriteLine($"----- {(int)res.StatusCode} {res.StatusCode}\n{(pretty.Length > 0 ? pretty : "(empty body)")}");
    return Results.Content(pretty, "application/json", Encoding.UTF8, (int)res.StatusCode);
}

// Bearer token payload, decoded and NOT validated (Graph validates it). null = no usable token.
JsonNode? Claims(HttpRequest req)
{
    var auth = req.Headers.Authorization.ToString();
    if (!auth.StartsWith("Bearer ", StringComparison.OrdinalIgnoreCase)) return null;
    var payload = auth[7..].Trim().Split('.').ElementAtOrDefault(1) ?? "";
    payload = payload.Replace('-', '+').Replace('_', '/').PadRight(payload.Length + (4 - payload.Length % 4) % 4, '=');
    try { return JsonNode.Parse(Convert.FromBase64String(payload)); }
    catch { return null; }
}

IResult NoToken() => Results.Json(
    new { error = "Send a delegated Microsoft Graph token: Authorization: Bearer <token> (see README, step 2)" },
    statusCode: StatusCodes.Status401Unauthorized);

record PimRequest(string? GroupId, string? AccessId, string? Duration, string? Justification);
