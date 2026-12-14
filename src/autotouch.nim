## Official Nim SDK for the Autotouch AI REST API.
##
## Built entirely on the Nim 2.0+ standard library with zero external
## dependencies. Supports authentication checks, lead management, company
## management, structured API errors, and injectable HTTP transports for
## offline unit testing.

import std/[httpclient, httpcore, json, options, os, strutils, uri]

const
  DefaultBaseUrl* = "https://app.autotouch.ai/api"
  DefaultTimeoutMs* = 30_000
  SdkVersion* = "0.1.0"
  DefaultUserAgent* = "autotouch-nim/" & SdkVersion
  EnvApiKey* = "AUTOTOUCH_API_KEY"
  EnvBaseUrl* = "AUTOTOUCH_BASE_URL"

  LeadContactChannelKeys = [
    "email",
    "email_addresses",
    "phone",
    "phone_number",
    "primary_phone",
    "phone_numbers",
  ]

type
  AutotouchRequest* = object
    httpMethod*: string
    url*: string
    headers*: seq[(string, string)]
    body*: string

  AutotouchResponse* = object
    statusCode*: int
    body*: string
    headers*: seq[(string, string)]

  AutotouchTransport* = proc(req: AutotouchRequest): AutotouchResponse {.closure.}

  AutotouchError* = object of CatchableError
    statusCode*: int
    rawBody*: string
    responseBody*: JsonNode

  AutotouchConfigError* = object of CatchableError

  AutotouchClient* = ref object
    apiKey: string
    baseUrl*: string
    userAgent*: string
    timeoutMs*: int
    transport: AutotouchTransport

proc `$`*(client: AutotouchClient): string =
  ## Formats client metadata without exposing the API key.
  if client == nil:
    return "AutotouchClient(nil)"
  "AutotouchClient(baseUrl=\"" & client.baseUrl & "\")"

proc isAuthError*(err: ref AutotouchError): bool =
  err != nil and err.statusCode == 401

proc isForbidden*(err: ref AutotouchError): bool =
  err != nil and err.statusCode == 403

proc isNotFound*(err: ref AutotouchError): bool =
  err != nil and err.statusCode == 404

proc isValidationError*(err: ref AutotouchError): bool =
  err != nil and (err.statusCode == 400 or err.statusCode == 422)

proc isRateLimited*(err: ref AutotouchError): bool =
  err != nil and err.statusCode == 429

proc isServerError*(err: ref AutotouchError): bool =
  err != nil and err.statusCode >= 500 and err.statusCode < 600

proc defaultTransport*(timeoutMs: int = DefaultTimeoutMs): AutotouchTransport =
  ## Returns the default std/httpclient transport. Compile with `-d:ssl` for
  ## HTTPS requests against https://app.autotouch.ai/api.
  result = proc(req: AutotouchRequest): AutotouchResponse =
    var http = newHttpClient(timeout = timeoutMs)
    defer: http.close()

    var hdrs = newHttpHeaders()
    for pair in req.headers:
      hdrs[pair[0]] = pair[1]

    let resp = http.request(
      url = req.url,
      httpMethod = req.httpMethod,
      body = req.body,
      headers = hdrs
    )

    var respHeaders: seq[(string, string)] = @[]
    if resp.headers != nil:
      for k, v in resp.headers.pairs:
        respHeaders.add((k, v))

    result = AutotouchResponse(
      statusCode: resp.code.int,
      body: resp.body,
      headers: respHeaders
    )

proc newAutotouchClient*(
  apiKey: string,
  baseUrl: string = DefaultBaseUrl,
  timeoutMs: int = DefaultTimeoutMs,
  userAgent: string = DefaultUserAgent,
  transport: AutotouchTransport = nil
): AutotouchClient =
  ## Constructs a new Autotouch API client authenticated with `apiKey`.
  let cleanKey = apiKey.strip()
  if cleanKey.len == 0:
    raise newException(
      AutotouchConfigError,
      "autotouch: missing API key; pass apiKey or set " & EnvApiKey
    )

  var cleanBase = baseUrl.strip()
  while cleanBase.endsWith("/"):
    cleanBase.removeSuffix("/")
  if cleanBase.len == 0:
    raise newException(AutotouchConfigError, "autotouch: baseUrl must not be empty")

  if timeoutMs <= 0:
    raise newException(AutotouchConfigError, "autotouch: timeoutMs must be positive")

  let cleanAgent = userAgent.strip()
  if cleanAgent.len == 0:
    raise newException(AutotouchConfigError, "autotouch: userAgent must not be empty")

  let activeTransport =
    if transport != nil: transport
    else: defaultTransport(timeoutMs)

  AutotouchClient(
    apiKey: cleanKey,
    baseUrl: cleanBase,
    userAgent: cleanAgent,
    timeoutMs: timeoutMs,
    transport: activeTransport
  )

proc newAutotouchClientFromEnv*(
  baseUrl: string = "",
  timeoutMs: int = DefaultTimeoutMs,
  userAgent: string = DefaultUserAgent,
  transport: AutotouchTransport = nil
): AutotouchClient =
  ## Constructs a client using `AUTOTOUCH_API_KEY` (and optional `AUTOTOUCH_BASE_URL`).
  let apiKey = getEnv(EnvApiKey)
  let resolvedBase =
    if baseUrl.strip().len > 0: baseUrl
    else:
      let envBase = getEnv(EnvBaseUrl).strip()
      if envBase.len > 0: envBase else: DefaultBaseUrl
  newAutotouchClient(
    apiKey = apiKey,
    baseUrl = resolvedBase,
    timeoutMs = timeoutMs,
    userAgent = userAgent,
    transport = transport
  )

proc requireNonEmpty(value, field: string): string =
  result = value.strip()
  if result.len == 0:
    raise newException(ValueError, "autotouch: " & field & " must be a non-empty string")

proc normalizeIds(ids: openArray[string], field: string): seq[string] =
  result = @[]
  for item in ids:
    let clean = item.strip()
    if clean.len > 0:
      result.add(clean)
  if result.len == 0:
    raise newException(
      ValueError,
      "autotouch: " & field & " must contain at least one non-empty ID"
    )

proc tryParseJson(raw: string): JsonNode =
  let trimmed = raw.strip()
  if trimmed.len == 0:
    return nil
  try:
    parseJson(trimmed)
  except CatchableError:
    nil

proc extractDetailMessage(detail: JsonNode): string =
  if detail == nil:
    return ""
  case detail.kind
  of JString:
    return detail.getStr().strip()
  of JArray:
    var parts: seq[string] = @[]
    for item in detail:
      if item.kind == JObject and item.hasKey("msg") and item["msg"].kind == JString:
        let msg = item["msg"].getStr().strip()
        if msg.len > 0:
          parts.add(msg)
    return parts.join("; ")
  of JObject:
    for key in ["message", "error", "detail"]:
      if detail.hasKey(key) and detail[key].kind == JString:
        let msg = detail[key].getStr().strip()
        if msg.len > 0:
          return msg
    return ""
  else:
    return ""

proc extractErrorMessage(statusCode: int, parsed: JsonNode, rawBody: string): string =
  if parsed != nil and parsed.kind == JObject:
    if parsed.hasKey("detail"):
      let detailMsg = extractDetailMessage(parsed["detail"])
      if detailMsg.len > 0:
        return detailMsg
    for key in ["message", "error"]:
      if parsed.hasKey(key) and parsed[key].kind == JString:
        let msg = parsed[key].getStr().strip()
        if msg.len > 0:
          return msg
  let trimmed = rawBody.strip()
  if trimmed.len > 0:
    return trimmed
  "request failed with status " & $statusCode

proc request*(
  client: AutotouchClient,
  httpMethod: string,
  path: string,
  body: JsonNode = nil
): JsonNode =
  ## Sends an authenticated JSON request to `path` relative to `client.baseUrl`.
  if client == nil:
    raise newException(ValueError, "autotouch: client must not be nil")

  let normalizedPath =
    if path.startsWith("/"): path
    else: "/" & path
  let fullUrl = client.baseUrl & normalizedPath
  let payloadStr = if body != nil: $body else: ""

  let req = AutotouchRequest(
    httpMethod: httpMethod.toUpperAscii(),
    url: fullUrl,
    headers: @[
      ("Authorization", "Bearer " & client.apiKey),
      ("Accept", "application/json"),
      ("Content-Type", "application/json"),
      ("User-Agent", client.userAgent),
    ],
    body: payloadStr
  )

  let resp = client.transport(req)
  let parsed = tryParseJson(resp.body)

  if resp.statusCode < 200 or resp.statusCode >= 300:
    let msg = extractErrorMessage(resp.statusCode, parsed, resp.body)
    var err = newException(
      AutotouchError,
      "autotouch: HTTP " & $resp.statusCode & ": " & msg
    )
    err.statusCode = resp.statusCode
    err.rawBody = resp.body
    err.responseBody = parsed
    raise err

  if parsed == nil:
    return newJObject()
  parsed

proc coerceEmployeeCount(obj: JsonNode): JsonNode =
  result = copy(obj)
  if result.hasKey("employee_count"):
    let val = result["employee_count"]
    case val.kind
    of JString, JNull:
      discard
    of JInt:
      result["employee_count"] = %($val.getInt())
    of JFloat:
      result["employee_count"] = %($val.getFloat())
    of JBool:
      result["employee_count"] = %($val.getBool())
    else:
      result["employee_count"] = %($val)

# ---------------------------------------------------------------------------
# Auth
# ---------------------------------------------------------------------------

proc authCheck*(client: AutotouchClient): JsonNode =
  ## Verifies the configured API key via `GET /auth/check`.
  client.request("GET", "/auth/check")

# ---------------------------------------------------------------------------
# Leads
# ---------------------------------------------------------------------------

proc createLead*(client: AutotouchClient, payload: JsonNode): JsonNode =
  ## Creates a lead via `POST /leads/`.
  if payload == nil or payload.kind != JObject:
    raise newException(ValueError, "autotouch: lead payload must be a JSON object")
  client.request("POST", "/leads/", payload)

proc getLead*(client: AutotouchClient, leadId: string): JsonNode =
  ## Retrieves a single lead by ID via `GET /leads/{id}`.
  let id = requireNonEmpty(leadId, "leadId")
  client.request("GET", "/leads/" & encodeUrl(id, usePlus = false))

proc updateLead*(client: AutotouchClient, leadId: string, payload: JsonNode): JsonNode =
  ## Updates scalar profile fields on an existing lead via `PUT /leads/{id}`.
  ## Contact channel fields (`email`, `email_addresses`, `phone`, `phone_number`,
  ## `primary_phone`, `phone_numbers`) and non-scalar values are omitted; use
  ## `addLeadContactChannels` to attach emails or phone numbers.
  let id = requireNonEmpty(leadId, "leadId")
  if payload == nil or payload.kind != JObject:
    raise newException(ValueError, "autotouch: lead update payload must be a JSON object")

  var filtered = newJObject()
  for k, v in payload.pairs:
    if k in LeadContactChannelKeys:
      continue
    if v.kind in {JObject, JArray}:
      continue
    filtered[k] = copy(v)

  client.request("PUT", "/leads/" & encodeUrl(id, usePlus = false), filtered)

proc addLeadContactChannels*(
  client: AutotouchClient,
  leadId: string,
  emails: openArray[string] = @[],
  phones: openArray[string] = @[]
): JsonNode =
  ## Merges additional emails and/or phone numbers onto an existing lead via
  ## `POST /leads/{id}/contact-channels`.
  let id = requireNonEmpty(leadId, "leadId")

  var cleanEmails: seq[string] = @[]
  for email in emails:
    let trimmed = email.strip()
    if trimmed.len > 0:
      cleanEmails.add(trimmed)

  var cleanPhones: seq[string] = @[]
  for phone in phones:
    let trimmed = phone.strip()
    if trimmed.len > 0:
      cleanPhones.add(trimmed)

  if cleanEmails.len == 0 and cleanPhones.len == 0:
    raise newException(
      ValueError,
      "autotouch: provide at least one non-empty email or phone contact channel"
    )

  var body = newJObject()
  if cleanEmails.len > 0:
    body["emails"] = %cleanEmails
  if cleanPhones.len > 0:
    body["phones"] = %cleanPhones

  client.request("POST", "/leads/" & encodeUrl(id, usePlus = false) & "/contact-channels", body)

proc queryLeads*(
  client: AutotouchClient,
  search: string = "",
  filter: JsonNode = nil,
  sort: JsonNode = nil,
  limit: int = 25,
  cursor: string = "",
  includeCount: Option[bool] = none(bool),
  includeResearchData: Option[bool] = none(bool),
  visibleColumns: seq[string] = @[]
): JsonNode =
  ## Searches, filters, and paginates leads via `POST /leads/query`.
  if limit < 1:
    raise newException(ValueError, "autotouch: limit must be at least 1")

  var pagination = %*{"limit": limit}
  let cleanCursor = cursor.strip()
  if cleanCursor.len > 0:
    pagination["cursor"] = %cleanCursor

  var body = %*{"pagination": pagination}
  let cleanSearch = search.strip()
  if cleanSearch.len > 0:
    body["search"] = %cleanSearch
  if filter != nil:
    body["filter"] = filter
  if sort != nil:
    body["sort"] = sort
  if includeCount.isSome:
    body["include_count"] = %includeCount.get()
  if includeResearchData.isSome:
    body["include_research_data"] = %includeResearchData.get()
  if visibleColumns.len > 0:
    body["visible_columns"] = %visibleColumns

  client.request("POST", "/leads/query", body)

proc deleteLeads*(client: AutotouchClient, leadIds: openArray[string]): JsonNode =
  ## Deletes one or more leads by ID via `POST /leads/delete` using the
  ## canonical `{"selection": {"mode": "ids", "ids": [...]}}` payload.
  let ids = normalizeIds(leadIds, "leadIds")
  let body = %*{
    "selection": {
      "mode": "ids",
      "ids": ids,
    }
  }
  client.request("POST", "/leads/delete", body)

proc primaryEmail*(lead: JsonNode): string =
  ## Returns the lead's primary email from `email` or `email_addresses`.
  if lead == nil or lead.kind != JObject:
    return ""
  if lead.hasKey("email") and lead["email"].kind == JString:
    let direct = lead["email"].getStr().strip()
    if direct.len > 0:
      return direct
  if lead.hasKey("email_addresses") and lead["email_addresses"].kind == JArray:
    var first = ""
    for entry in lead["email_addresses"]:
      var addrStr = ""
      var isPrimary = false
      case entry.kind
      of JString:
        addrStr = entry.getStr().strip()
      of JObject:
        if entry.hasKey("address") and entry["address"].kind == JString:
          addrStr = entry["address"].getStr().strip()
        elif entry.hasKey("email") and entry["email"].kind == JString:
          addrStr = entry["email"].getStr().strip()
        if entry.hasKey("is_primary") and entry["is_primary"].kind == JBool:
          isPrimary = entry["is_primary"].getBool()
        elif entry.hasKey("primary") and entry["primary"].kind == JBool:
          isPrimary = entry["primary"].getBool()
      else:
        discard
      if addrStr.len > 0:
        if isPrimary:
          return addrStr
        if first.len == 0:
          first = addrStr
    return first
  ""

# ---------------------------------------------------------------------------
# Companies
# ---------------------------------------------------------------------------

proc createCompany*(client: AutotouchClient, payload: JsonNode): JsonNode =
  ## Creates a company via `POST /companies/`. Coerces `employee_count` to a
  ## JSON string as required by the Autotouch REST API.
  if payload == nil or payload.kind != JObject:
    raise newException(ValueError, "autotouch: company payload must be a JSON object")
  let body = coerceEmployeeCount(payload)
  client.request("POST", "/companies/", body)

proc getCompany*(client: AutotouchClient, companyId: string): JsonNode =
  ## Retrieves a single company by ID via `GET /companies/{id}`.
  let id = requireNonEmpty(companyId, "companyId")
  client.request("GET", "/companies/" & encodeUrl(id, usePlus = false))

proc updateCompany*(
  client: AutotouchClient,
  companyId: string,
  payload: JsonNode
): JsonNode =
  ## Updates mutable company fields via `PATCH /companies/{id}`.
  ## Omits `domain` (immutable on update) and coerces `employee_count` to a string.
  let id = requireNonEmpty(companyId, "companyId")
  if payload == nil or payload.kind != JObject:
    raise newException(ValueError, "autotouch: company update payload must be a JSON object")

  var body = coerceEmployeeCount(payload)
  if body.hasKey("domain"):
    body.delete("domain")

  client.request("PATCH", "/companies/" & encodeUrl(id, usePlus = false), body)

proc queryCompanies*(
  client: AutotouchClient,
  search: string = "",
  qualifiedOnly: bool = false,
  filter: JsonNode = nil,
  sort: string = "",
  order: string = "",
  limit: int = 25,
  offset: Option[int] = none(int),
  cursor: string = "",
  includeMemory: Option[bool] = none(bool),
  columns: seq[string] = @[]
): JsonNode =
  ## Searches, filters, and paginates companies via `POST /companies/query`.
  if limit < 1:
    raise newException(ValueError, "autotouch: limit must be at least 1")

  var body = %*{
    "qualified_only": qualifiedOnly,
    "limit": limit,
  }
  let cleanSearch = search.strip()
  if cleanSearch.len > 0:
    body["search"] = %cleanSearch
  if filter != nil:
    body["filter"] = filter
  let cleanSort = sort.strip()
  if cleanSort.len > 0:
    body["sort"] = %cleanSort
  let cleanOrder = order.strip()
  if cleanOrder.len > 0:
    body["order"] = %cleanOrder
  if offset.isSome:
    body["offset"] = %offset.get()
  let cleanCursor = cursor.strip()
  if cleanCursor.len > 0:
    body["cursor"] = %cleanCursor
  if includeMemory.isSome:
    body["include_memory"] = %includeMemory.get()
  if columns.len > 0:
    body["columns"] = %columns

  client.request("POST", "/companies/query", body)

proc deleteCompanies*(client: AutotouchClient, companyIds: openArray[string]): JsonNode =
  ## Deletes one or more companies by ID via `POST /companies/delete` using the
  ## canonical `{"selection": {"mode": "ids", "ids": [...]}}` payload.
  let ids = normalizeIds(companyIds, "companyIds")
  let body = %*{
    "selection": {
      "mode": "ids",
      "ids": ids,
    }
  }
  client.request("POST", "/companies/delete", body)
