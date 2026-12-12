using System.Net;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Text.Json;
using Microsoft.Playwright;

namespace Lembos.Deploy.Upgrade;

/// <summary>
/// The platform's GraphQL API, signed in as the administrator, as a person's own script signs in: the
/// <c>lembos-cli</c> client's device flow, approved in a browser where the administrator is signed in.
/// </summary>
/// <remarks>
/// The refresh token is what the second check starts from: Identity must still honour a token it issued before the
/// upgrade. Identity rotates it on every refresh, so <see cref="RefreshToken"/> is always the newest one.
/// </remarks>
internal sealed class Platform : IDisposable
{
    public const string Identity = "https://identity.dev.localhost:4433";
    public const string Api = "https://orchestrator.dev.localhost:4433/graphql";

    /// <summary>The most a connection gives in one page.</summary>
    private const int PageSize = 50;

    private readonly HttpClient _http = new();
    private string _accessToken;

    private Platform(string accessToken, string refreshToken)
    {
        _accessToken = accessToken;
        RefreshToken = refreshToken;
    }

    public string RefreshToken { get; private set; }

    /// <summary>Signs in with the device flow, approving the code in <paramref name="signedIn"/>.</summary>
    public static async Task<Platform> SignInAsync(IBrowserContext signedIn)
    {
        using var http = new HttpClient();
        var device = await PostFormAsync(http, "/connect/device", new()
        {
            ["client_id"] = "lembos-cli",
            ["scope"] = "openid offline_access platform"
        });

        if (!device.IsSuccess)
            throw new InvalidOperationException($"Identity gave no device code: {device.Error}");

        var page = await signedIn.NewPageAsync();
        await page.GotoAsync(device.Body.GetProperty("verification_uri_complete").GetString()!);
        await page.GetByRole(AriaRole.Button, new PageGetByRoleOptions { Name = "Yes", Exact = true }).ClickAsync();
        await page.CloseAsync();

        var interval = device.Body.TryGetProperty("interval", out var seconds) ? seconds.GetInt32() : 5;

        for (var attempt = 0; attempt < 24; attempt++)
        {
            var token = await PostFormAsync(http, "/connect/token", new()
            {
                ["grant_type"] = "urn:ietf:params:oauth:grant-type:device_code",
                ["client_id"] = "lembos-cli",
                ["device_code"] = device.Body.GetProperty("device_code").GetString()!
            });

            if (token.IsSuccess)
                return From(token.Body);

            if (token.Code is not ("authorization_pending" or "slow_down"))
                throw new InvalidOperationException($"Identity refused the approved device code: {token.Error}");

            await Task.Delay(TimeSpan.FromSeconds(interval));
        }

        throw new InvalidOperationException("Identity did not issue a token within two minutes of the approval.");
    }

    /// <summary>Signs in with a refresh token kept from earlier; null with Identity's reason where it is refused.</summary>
    public static async Task<(Platform? Platform, string? Refused)> RefreshAsync(string refreshToken)
    {
        using var http = new HttpClient();
        var token = await RefreshedAsync(http, refreshToken);
        return token.IsSuccess ? (From(token.Body), null) : (null, token.Error);
    }

    public async Task<JsonElement> QueryAsync(string document, object? variables = null)
    {
        for (var attempt = 1; ; attempt++)
        {
            using var request = new HttpRequestMessage(HttpMethod.Post, Api)
            {
                Content = JsonContent.Create(new { query = document, variables })
            };
            request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", _accessToken);

            using var response = await _http.SendAsync(request);

            // An access token lasts a few minutes, and a check runs longer.
            if (response.StatusCode == HttpStatusCode.Unauthorized && attempt == 1)
            {
                await RenewAsync();
                continue;
            }

            if (response.StatusCode == HttpStatusCode.TooManyRequests && attempt < 10)
            {
                await Task.Delay(response.Headers.RetryAfter?.Delta ?? TimeSpan.FromSeconds(10));
                continue;
            }

            var body = await response.Content.ReadFromJsonAsync<JsonElement>();

            if (body.TryGetProperty("errors", out var errors) && errors.GetArrayLength() > 0)
            {
                if (RetryAfter(errors[0]) is { } wait && attempt < 10)
                {
                    await Task.Delay(wait);
                    continue;
                }

                var messages = errors.EnumerateArray().Select(error => error.GetProperty("message").GetString());
                throw new InvalidOperationException($"The API refused a request ({response.StatusCode}): {string.Join("; ", messages)}");
            }

            response.EnsureSuccessStatusCode();
            return body.GetProperty("data");
        }
    }

    /// <summary>Runs a mutation, and fails with its errors where its payload has any.</summary>
    public async Task MutateAsync(string field, string document, object variables)
    {
        var errors = (await QueryAsync(document, variables)).GetProperty(field).GetProperty("errors");

        if (errors.GetArrayLength() > 0)
        {
            var messages = errors.EnumerateArray()
                .Select(error => error.TryGetProperty("message", out var message) ? message.GetString() : error.GetRawText());
            throw new InvalidOperationException($"{field} was refused: {string.Join("; ", messages)}");
        }
    }

    /// <summary>Every node of a list query, page by page.</summary>
    public async Task<IReadOnlyList<JsonElement>> ListAsync(string field, string selection)
    {
        var nodes = new List<JsonElement>();
        string? after = null;

        do
        {
            var connection = (await QueryAsync(
                $"query List($after: String) {{ {field}(first: {PageSize}, after: $after) {{ pageInfo {{ hasNextPage endCursor }} nodes {{ {selection} }} }} }}",
                new { after })).GetProperty(field);

            nodes.AddRange(connection.GetProperty("nodes").EnumerateArray());

            var pageInfo = connection.GetProperty("pageInfo");
            after = pageInfo.GetProperty("hasNextPage").GetBoolean() ? pageInfo.GetProperty("endCursor").GetString() : null;
        }
        while (after is not null);

        return nodes;
    }

    public void Dispose() => _http.Dispose();

    private async Task RenewAsync()
    {
        var token = await RefreshedAsync(_http, RefreshToken);

        if (!token.IsSuccess)
            throw new InvalidOperationException($"Identity refused to renew the access token: {token.Error}");

        _accessToken = token.Body.GetProperty("access_token").GetString()!;
        RefreshToken = token.Body.GetProperty("refresh_token").GetString()!;
    }

    private static Platform From(JsonElement token) =>
        new(token.GetProperty("access_token").GetString()!, token.GetProperty("refresh_token").GetString()!);

    private static Task<TokenReply> RefreshedAsync(HttpClient http, string refreshToken) =>
        PostFormAsync(http, "/connect/token", new()
        {
            ["grant_type"] = "refresh_token",
            ["client_id"] = "lembos-cli",
            ["refresh_token"] = refreshToken
        });

    /// <summary>A budget refusal's wait: the error code <c>RATE_LIMITED</c> with <c>retryAfter</c> in seconds.</summary>
    private static TimeSpan? RetryAfter(JsonElement error) =>
        error.TryGetProperty("extensions", out var extensions)
        && extensions.TryGetProperty("code", out var code) && code.GetString() == "RATE_LIMITED"
            ? TimeSpan.FromSeconds(extensions.TryGetProperty("retryAfter", out var seconds) ? seconds.GetDouble() : 10)
            : null;

    private static async Task<TokenReply> PostFormAsync(HttpClient http, string path, Dictionary<string, string> form)
    {
        using var response = await http.PostAsync(Identity + path, new FormUrlEncodedContent(form));
        var text = await response.Content.ReadAsStringAsync();
        var body = text.Length > 0 && text[0] == '{' ? JsonDocument.Parse(text).RootElement.Clone() : default;

        return new TokenReply(response.IsSuccessStatusCode, body, text, (int)response.StatusCode);
    }

    private sealed record TokenReply(bool IsSuccess, JsonElement Body, string Text, int Status)
    {
        public string? Code => Body.ValueKind == JsonValueKind.Object && Body.TryGetProperty("error", out var code) ? code.GetString() : null;

        public string Error => Body.ValueKind == JsonValueKind.Object && Body.TryGetProperty("error_description", out var description)
            ? $"{Code}: {description.GetString()}"
            : $"{Status} {Text}";
    }
}
