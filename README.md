# Autotouch Nim SDK

[![CI](https://github.com/Autotouch-AI/autotouch-nim/actions/workflows/ci.yml/badge.svg)](https://github.com/Autotouch-AI/autotouch-nim/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

Official Nim SDK for [Autotouch AI](https://www.autotouch.ai).

Autotouch is the AI-first sales engagement platform for growing sales teams. AI agents research accounts, find verified emails and mobiles, build sequences and queue parallel-dialer calls. Reps approve every email and message before it goes out, and have the conversations.

- **Zero external runtime dependencies** — built entirely on the Nim 2.0+ standard library (`std/httpclient`, `std/json`, `std/os`, `std/strutils`).
- **Full REST API coverage** — auth checks, leads CRUD, scalar-only updates, contact channels, company CRUD, search queries, and canonical bulk deletes.
- **Injectable HTTP transport** — pass a custom `AutotouchTransport` proc for clean offline unit tests.
- **Structured API errors** — inspect HTTP status codes and extracted server error messages via `AutotouchError`.

## Installation

```bash
nimble install autotouch
```

Or add to your `.nimble` file:

```nim
requires "nim >= 2.0.0"
requires "autotouch >= 0.1.0"
```

When compiling code that makes live HTTPS requests against `https://app.autotouch.ai/api`, compile with `-d:ssl`:

```bash
nim c -d:ssl -r your_app.nim
```

## Authentication

Generate a scoped Developer API Key in [Autotouch](https://app.autotouch.ai) (**Settings -> Developer API Keys**). See the [Autotouch REST API documentation](https://www.autotouch.ai/docs/api) for required scopes (`leads:read`, `leads:write`, `companies:read`, `companies:write`).

Export `AUTOTOUCH_API_KEY` and call `newAutotouchClientFromEnv()`, or pass your key directly to `newAutotouchClient()`:

```bash
export AUTOTOUCH_API_KEY="your-api-key"
```

```nim
import std/json
import autotouch

let client = newAutotouchClientFromEnv()
let auth = client.authCheck()
echo auth.pretty()
```

## Quickstart

### Leads

```nim
import std/[json, options]
import autotouch

let client = newAutotouchClientFromEnv()

# Create a lead (POST /leads/)
let lead = client.createLead(%*{
  "email": "alex@acme.com",
  "first_name": "Alex",
  "last_name": "Rivera",
  "title": "VP of Sales",
  "company_name": "Acme Corp",
  "company_domain": "acme.com",
  "lead_status": "qualified"
})

let leadId = lead["id"].getStr()

# Fetch a lead (GET /leads/{id})
let fetched = client.getLead(leadId)
echo fetched.primaryEmail()

# Update scalar profile fields only (PUT /leads/{id})
discard client.updateLead(leadId, %*{
  "title": "SVP of Sales",
  "lead_status": "active"
})

# Add additional emails or phones (POST /leads/{id}/contact-channels)
discard client.addLeadContactChannels(
  leadId,
  emails = ["alex.rivera@acme.com"],
  phones = ["+14155550199"]
)

# Query leads (POST /leads/query)
let page = client.queryLeads(
  search = "alex@acme.com",
  limit = 25,
  includeCount = some(true)
)

# Delete leads by ID (POST /leads/delete)
discard client.deleteLeads([leadId])
```

### Companies

```nim
import std/[json, options]
import autotouch

let client = newAutotouchClientFromEnv()

# Create a company (POST /companies/) — employee_count is always serialized as a string
let company = client.createCompany(%*{
  "name": "Acme Corp",
  "domain": "acme.com",
  "industry": "B2B Software",
  "employee_count": "120"
})

let companyId = company["id"].getStr()

# Fetch a company (GET /companies/{id})
let fetched = client.getCompany(companyId)

# Update mutable fields (PATCH /companies/{id}) — domain is automatically omitted
discard client.updateCompany(companyId, %*{
  "employee_count": "150",
  "industry": "Enterprise Software"
})

# Query companies (POST /companies/query)
let results = client.queryCompanies(
  search = "Acme",
  qualifiedOnly = false,
  limit = 25
)

# Delete companies by ID (POST /companies/delete)
discard client.deleteCompanies([companyId])
```

## Error Handling

```nim
import autotouch

let client = newAutotouchClientFromEnv()

try:
  discard client.getLead("nonexistent-id")
except AutotouchError as e:
  if e.isNotFound():
    echo "Lead not found: ", e.msg
  elif e.isAuthError():
    echo "Check AUTOTOUCH_API_KEY: ", e.msg
  else:
    echo "API error (HTTP ", e.statusCode, "): ", e.msg
```

## Testing

```bash
nimble test
```

## Documentation and Links

- Website: [https://www.autotouch.ai](https://www.autotouch.ai)
- API Documentation: [https://www.autotouch.ai/docs/api](https://www.autotouch.ai/docs/api)
- Support: `support@autotouch.ai`

## License

MIT — see [LICENSE](LICENSE).
