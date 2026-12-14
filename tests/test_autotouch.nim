import std/[json, options, os, strutils, unittest]
import autotouch

proc findHeader(headers: seq[(string, string)], name: string): string =
  let needle = name.toLowerAscii()
  for pair in headers:
    if pair[0].toLowerAscii() == needle:
      return pair[1]
  ""

suite "Autotouch Nim SDK":
  test "client configuration and API key redaction":
    expect(AutotouchConfigError):
      discard newAutotouchClient("   ")

    expect(AutotouchConfigError):
      discard newAutotouchClient("test-key", baseUrl = "   ")

    expect(AutotouchConfigError):
      discard newAutotouchClient("test-key", timeoutMs = 0)

    let client = newAutotouchClient(
      "secret-api-key-123",
      baseUrl = "https://app.autotouch.ai/api///"
    )
    check client.baseUrl == "https://app.autotouch.ai/api"
    check "secret-api-key-123" notin $client

  test "newAutotouchClientFromEnv reads environment variables":
    putEnv("AUTOTOUCH_API_KEY", "env-key-42")
    putEnv("AUTOTOUCH_BASE_URL", "https://example.autotouch.ai/api/")
    defer:
      delEnv("AUTOTOUCH_API_KEY")
      delEnv("AUTOTOUCH_BASE_URL")

    var captured: AutotouchRequest
    let client = newAutotouchClientFromEnv(
      transport = proc(req: AutotouchRequest): AutotouchResponse =
        captured = req
        AutotouchResponse(statusCode: 200, body: """{"ok": true}""")
    )
    check client.baseUrl == "https://example.autotouch.ai/api"
    let res = client.authCheck()
    check res["ok"].getBool() == true
    check findHeader(captured.headers, "Authorization") == "Bearer env-key-42"

  test "GET /auth/check sends required headers":
    var captured: AutotouchRequest
    let client = newAutotouchClient(
      "at_live_test",
      transport = proc(req: AutotouchRequest): AutotouchResponse =
        captured = req
        AutotouchResponse(
          statusCode: 200,
          body: """{"ok": true, "email": "rep@acme.com", "granted_scopes": ["leads:read", "leads:write"]}"""
        )
    )

    let res = client.authCheck()
    check captured.httpMethod == "GET"
    check captured.url == "https://app.autotouch.ai/api/auth/check"
    check findHeader(captured.headers, "Authorization") == "Bearer at_live_test"
    check findHeader(captured.headers, "Accept") == "application/json"
    check findHeader(captured.headers, "Content-Type") == "application/json"
    check findHeader(captured.headers, "User-Agent").startsWith("autotouch-nim/")
    check res["ok"].getBool() == true
    check res["email"].getStr() == "rep@acme.com"

  test "lead CRUD, scalar-only PUT, contact channels, query, and canonical delete":
    var requests: seq[AutotouchRequest] = @[]
    let client = newAutotouchClient(
      "at_key",
      transport = proc(req: AutotouchRequest): AutotouchResponse =
        requests.add(req)
        if req.httpMethod == "POST" and req.url.endsWith("/leads/"):
          return AutotouchResponse(statusCode: 201, body: """{"id": "lead_1", "email": "alex@acme.com"}""")
        if req.httpMethod == "GET" and req.url.endsWith("/leads/lead_1"):
          return AutotouchResponse(
            statusCode: 200,
            body: """{"id": "lead_1", "email_addresses": [{"address": "alt@acme.com"}, {"address": "alex@acme.com", "is_primary": true}]}"""
          )
        if req.httpMethod == "PUT" and req.url.endsWith("/leads/lead_1"):
          return AutotouchResponse(statusCode: 200, body: """{"id": "lead_1", "title": "SVP of Sales"}""")
        if req.httpMethod == "POST" and req.url.endsWith("/leads/lead_1/contact-channels"):
          return AutotouchResponse(statusCode: 200, body: """{"lead": {"id": "lead_1"}}""")
        if req.httpMethod == "POST" and req.url.endsWith("/leads/query"):
          return AutotouchResponse(statusCode: 200, body: """{"leads": [{"id": "lead_1"}], "has_more": false}""")
        if req.httpMethod == "POST" and req.url.endsWith("/leads/delete"):
          return AutotouchResponse(statusCode: 200, body: """{"success": true, "deleted_count": 2}""")
        AutotouchResponse(statusCode: 404, body: """{"detail": "not found"}""")
    )

    let created = client.createLead(%*{
      "email": "alex@acme.com",
      "first_name": "Alex",
      "last_name": "Rivera",
      "title": "VP of Sales"
    })
    check created["id"].getStr() == "lead_1"
    check requests[^1].httpMethod == "POST"
    check requests[^1].url == "https://app.autotouch.ai/api/leads/"

    let fetched = client.getLead("lead_1")
    check fetched.primaryEmail() == "alex@acme.com"
    check requests[^1].httpMethod == "GET"
    check requests[^1].url == "https://app.autotouch.ai/api/leads/lead_1"

    let updated = client.updateLead("lead_1", %*{
      "title": "SVP of Sales",
      "lead_status": "qualified",
      "email": "ignored@acme.com",
      "email_addresses": ["ignored@acme.com"],
      "phone_number": "+14155550100",
      "phone_numbers": ["+14155550100"],
      "custom_fields": {"nested": true}
    })
    check updated["title"].getStr() == "SVP of Sales"
    let putBody = parseJson(requests[^1].body)
    check putBody.hasKey("title")
    check putBody.hasKey("lead_status")
    check not putBody.hasKey("email")
    check not putBody.hasKey("email_addresses")
    check not putBody.hasKey("phone_number")
    check not putBody.hasKey("phone_numbers")
    check not putBody.hasKey("custom_fields")

    let chResp = client.addLeadContactChannels(
      "lead_1",
      emails = ["alex.rivera@acme.com"],
      phones = ["+14155550199"]
    )
    check chResp["lead"]["id"].getStr() == "lead_1"
    let chBody = parseJson(requests[^1].body)
    check chBody["emails"] == %["alex.rivera@acme.com"]
    check chBody["phones"] == %["+14155550199"]

    expect(ValueError):
      discard client.addLeadContactChannels("lead_1")

    let queryResp = client.queryLeads(
      search = "alex@acme.com",
      limit = 10,
      cursor = "cur_1",
      includeCount = some(true)
    )
    check queryResp["leads"].len == 1
    let qBody = parseJson(requests[^1].body)
    check qBody["pagination"]["limit"].getInt() == 10
    check qBody["pagination"]["cursor"].getStr() == "cur_1"
    check qBody["search"].getStr() == "alex@acme.com"
    check qBody["include_count"].getBool() == true

    let delResp = client.deleteLeads(["lead_1", " lead_2 "])
    check delResp["deleted_count"].getInt() == 2
    let delBody = parseJson(requests[^1].body)
    check delBody == %*{
      "selection": {
        "mode": "ids",
        "ids": ["lead_1", "lead_2"]
      }
    }

  test "company CRUD, string employee_count, PATCH omits domain, query, and canonical delete":
    var requests: seq[AutotouchRequest] = @[]
    let client = newAutotouchClient(
      "at_key",
      transport = proc(req: AutotouchRequest): AutotouchResponse =
        requests.add(req)
        if req.httpMethod == "POST" and req.url.endsWith("/companies/"):
          return AutotouchResponse(statusCode: 201, body: """{"id": "comp_1", "name": "Acme Corp"}""")
        if req.httpMethod == "GET" and req.url.endsWith("/companies/comp_1"):
          return AutotouchResponse(statusCode: 200, body: """{"id": "comp_1", "domain": "acme.com"}""")
        if req.httpMethod == "PATCH" and req.url.endsWith("/companies/comp_1"):
          return AutotouchResponse(statusCode: 200, body: """{"id": "comp_1", "employee_count": "250"}""")
        if req.httpMethod == "POST" and req.url.endsWith("/companies/query"):
          return AutotouchResponse(statusCode: 200, body: """{"companies": [{"id": "comp_1"}], "has_more": false}""")
        if req.httpMethod == "POST" and req.url.endsWith("/companies/delete"):
          return AutotouchResponse(statusCode: 200, body: """{"success": true, "deleted_count": 1}""")
        AutotouchResponse(statusCode: 404, body: """{"detail": "not found"}""")
    )

    let created = client.createCompany(%*{
      "name": "Acme Corp",
      "domain": "acme.com",
      "employee_count": 250
    })
    check created["id"].getStr() == "comp_1"
    let createBody = parseJson(requests[^1].body)
    check createBody["employee_count"].kind == JString
    check createBody["employee_count"].getStr() == "250"

    let fetched = client.getCompany("comp_1")
    check fetched["domain"].getStr() == "acme.com"

    let updated = client.updateCompany("comp_1", %*{
      "name": "Acme Corporation",
      "domain": "should-be-omitted.com",
      "employee_count": 500
    })
    check updated["id"].getStr() == "comp_1"
    let patchBody = parseJson(requests[^1].body)
    check not patchBody.hasKey("domain")
    check patchBody["name"].getStr() == "Acme Corporation"
    check patchBody["employee_count"].kind == JString
    check patchBody["employee_count"].getStr() == "500"

    let queryResp = client.queryCompanies(
      search = "Acme",
      qualifiedOnly = true,
      limit = 15,
      offset = some(5)
    )
    check queryResp["companies"].len == 1
    let qBody = parseJson(requests[^1].body)
    check qBody["search"].getStr() == "Acme"
    check qBody["qualified_only"].getBool() == true
    check qBody["limit"].getInt() == 15
    check qBody["offset"].getInt() == 5

    let delResp = client.deleteCompanies(["comp_1"])
    check delResp["deleted_count"].getInt() == 1
    let delBody = parseJson(requests[^1].body)
    check delBody == %*{
      "selection": {
        "mode": "ids",
        "ids": ["comp_1"]
      }
    }

  test "structured API error handling":
    let client = newAutotouchClient(
      "bad_key",
      transport = proc(req: AutotouchRequest): AutotouchResponse =
        if req.url.endsWith("/auth/check"):
          return AutotouchResponse(statusCode: 401, body: """{"detail": "Invalid API key"}""")
        if req.url.endsWith("/leads/missing"):
          return AutotouchResponse(statusCode: 404, body: """{"message": "Lead not found"}""")
        if req.url.endsWith("/leads/"):
          return AutotouchResponse(
            statusCode: 422,
            body: """{"detail": [{"msg": "field required"}, {"msg": "invalid email"}]}"""
          )
        AutotouchResponse(statusCode: 503, body: "service unavailable")
    )

    try:
      discard client.authCheck()
      fail()
    except AutotouchError as e:
      check e.isAuthError()
      check e.statusCode == 401
      check "Invalid API key" in e.msg

    try:
      discard client.getLead("missing")
      fail()
    except AutotouchError as e:
      check e.isNotFound()
      check "Lead not found" in e.msg

    try:
      discard client.createLead(%*{})
      fail()
    except AutotouchError as e:
      check e.isValidationError()
      check "field required; invalid email" in e.msg

    try:
      discard client.queryCompanies()
      fail()
    except AutotouchError as e:
      check e.isServerError()
      check e.statusCode == 503
      check "service unavailable" in e.msg
