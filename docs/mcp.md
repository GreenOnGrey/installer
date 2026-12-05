# MCP servers

Optional MCP servers for Nabu agents (`FTR.NAB.CMN-0006`). Each one is enabled by its own option in the config file, and all are off by default. The wizard lists them with the memory each one requests. The chart, images and server descriptions are released by the repository [mcps](https://github.com/GreenOnGrey/mcps), and `MCP_CHART_VERSION` in `config/versions.env` pins the version.

Servers are installed by the release `mcp-servers` in the namespace `mcp` and are available only to the Nabu `api` (through network policies, enforced by the stand's kindnet). Nothing is published outside.

| Option | Server | Memory (request / limit) | Image, disk |
|---|---|---|---|
| `MCP_DOCLING=true` | Document conversion: `docling-serve` (CPU, OCR `ru`, `en`) and `docling-mcp` | ~1.5 / 5 GiB | ~4.4 GB |
| `MCP_SEARCH=true` | Web search (`FTR.INFRA.MCPS-0003`): our own server `search-mcp` over the DeepSeek Search and Fetch APIs | ~0.13 / 0.25 GiB | ~0.2 GB |
| `MCP_YANDEX_MAIL=true` | Read-only Yandex Mail: our own server `imap-mcp` | ~0.06 / 0.25 GiB | ~0.1 GB |
| `MCP_DOCGEN=true` | Creating, editing and converting documents (`FTR.NAB.CHAT-0003`): our own server `docgen-mcp` and `doc-convert` (Gotenberg, which is LibreOffice and Chromium without network, and the `legacy` sidecar); it also turns on the DOCX/XLSX/PPTX preview in Nabu | ~0.9 / 4 GiB | ~2.5 GB |
| `MCP_JIRA=true` | Read-only Jira (`FTR.INFRA.MCPS-0001`): issues, projects, sprints and comments, each user with their own access | ~0.5 / 1 GiB | ~0.4 GB |
| `MCP_CONFLUENCE=true` | Read-only Confluence: pages, spaces, attachments and comments, each user with their own access | ~0.5 / 1 GiB | ~0.4 GB |
| `MCP_GITLAB=true` | Read-only GitLab: projects, merge requests, issues, pipelines and files, a personal access token of each user | ~0.25 / 0.5 GiB | ~0.3 GB |
| `MCP_CLICKHOUSE=true` | Read-only ClickHouse: `SELECT` through the HTTP interface with the login and password of each user | ~0.25 / 0.5 GiB | ~0.3 GB |
| `MCP_GREENPLUM=true` | Read-only Greenplum (`FTR.INFRA.MCPS-0002`): `SELECT`, schemas, tables, columns and view definitions, with the login and password of each user | ~0.25 / 0.5 GiB | ~0.35 GB |

## Turning a server on and off

`install` stores the MCP settings in the ConfigMap `installer/installer-config`, so a later `install` without them keeps the servers. Removing an option from the file does not turn a server off. Set `MCP_<NAME>=false` explicitly, and the next `install` removes the server.

A server enabled on a running stand is deployed by `update mcp-servers` alone, without the rest of the install. The checks of the stand that `update` runs first treat servers that are enabled but not rolled out yet as a warning, not a failure, so the first enable needs no `install`. A chart of `mcp-servers` other than the one the installer pins is a warning too: the old server may answer with other tools, and `update` rolls the new chart out itself.

## A site of the company network

The servers reach the internet and, besides it, the networks of `MCP_EGRESS_ALLOW`: the private ranges are closed to them, and the list opens the listed networks in the network policy. Give the networks of the systems the servers must reach, not the whole company network. The web search does not use the list: it reads pages through DeepSeek, and an address of the company network stays unreadable (`FTR.INFRA.MCPS-0003` R7).

## Memory

Before the deploy, `install` checks the memory budget (two thirds of the node memory, like the `resources` check). If the servers do not fit, it exits with code 2 before anything changes and says which `MK_MEMORY` is needed; on an existing cluster, how much memory is missing. Set that value in the configuration and run `./installer update --resize --yes` to apply it to the existing minikube profile without deleting its data.

On minikube the node is a container of `MK_MEMORY`: it reports the memory of the machine, but it cannot use more than the profile, so the budget follows the smaller of the two. Requests are small, the limits are overcommitted, and the actual usage can reach them: `docling` is the heaviest server (limit about 5 GiB). 12g holds the stand with all servers on a 16 GB machine; on a 15 GB machine the stand with `docling` can exhaust the host — turn it off or add memory. When the node is under pressure the `resources` check fails and names `MemoryPressure`/`PIDPressure`/`DiskPressure`, because a node without memory cannot start the probes, hooks and liveness execs.

## Personal servers of the company systems

Jira, Confluence, GitLab and ClickHouse already exist in the company network: the stand installs only a
server that speaks to them (`FTR.INFRA.MCPS-0001`). The server holds no account of its own: the token of the
user comes from the proxy of Nabu in every request, so the agent sees exactly what the person sees, and the
server keeps nothing. A server is read-only: write tools are absent from its list, and a call by name is
refused.

Each server needs the address of its system in the config file, because a user cannot choose it: otherwise a
token could be sent to a stranger's host. One system of one product per stand.

| Option | The address | Access of a user |
|---|---|---|
| `MCP_JIRA=true` | `MCP_JIRA_URL`, `MCP_JIRA_AUTH_MODE` (`cloud` or `dc`), `MCP_JIRA_CLOUD_ID` for Cloud | OAuth 2.0 (3LO) of Atlassian Cloud or a personal access token of Data Center |
| `MCP_CONFLUENCE=true` | `MCP_CONFLUENCE_URL`, `MCP_CONFLUENCE_AUTH_MODE`, `MCP_CONFLUENCE_CLOUD_ID` | the same |
| `MCP_GITLAB=true` | `MCP_GITLAB_URL`, for example `https://gitlab.company.ru` | a personal access token with the scope `read_api` |
| `MCP_CLICKHOUSE=true` | `MCP_CLICKHOUSE_HOST`, `MCP_CLICKHOUSE_PORT` (8443 for HTTPS, 8123 for HTTP), `MCP_CLICKHOUSE_SCHEME` | the login and password of a ClickHouse user, entered as `login:password` |
| `MCP_GREENPLUM=true` | `MCP_GREENPLUM_HOST`, `MCP_GREENPLUM_PORT` (5432), `MCP_GREENPLUM_DATABASE`, `MCP_GREENPLUM_SSLMODE` | the login and password of a Greenplum user, entered as `login:password` |

### Greenplum: a user for reading

The server works only for reading, but the account should be read-only as well: two lines of defence cost
nothing. Create a role that can read the schemas an analyst needs and nothing else:

```sql
create role analyst_readonly login password '<password>';
grant usage on schema mart to analyst_readonly;
grant select on all tables in schema mart to analyst_readonly;
alter default privileges in schema mart grant select on tables to analyst_readonly;
```

Check that the role cannot write (`has_schema_privilege` must answer `false` for `CREATE`), and hand the pair
`analyst_readonly:<password>` to the analyst: it goes into the item of the catalog as `login:password`.

The systems are usually inside the company network, whose ranges are closed to the servers: list their
networks in `MCP_EGRESS_ALLOW`, as for a site of the company network. A private certificate of the company CA
goes into a Secret of the namespace `mcp` with the key `ca.crt`; name it in `MCP_CA_SECRET`, and the servers
mount it and trust it.

For Atlassian Cloud, an administrator registers one OAuth 2.0 (3LO) app per stand at
[developer.atlassian.com](https://developer.atlassian.com/console/myapps/): *Create → OAuth 2.0 integration*,
then *Authorization → Callback URL* is `https://<Nabu api>/api/v1/oauth/callback/<entry id>` of the catalog
entry, and the permissions are the read scopes of Jira and Confluence. The *cloud id* of the site is on
`https://<site>.atlassian.net/_edge/tenant_info`. `./installer creds` prints the authorize and token addresses
and the scopes; the client id and secret go to the catalog entry, as for Yandex Mail. For Data Center the
users paste their personal access tokens and no app is needed.

For ClickHouse, make a user for the agents that may only read: `CREATE SETTINGS PROFILE ro SETTINGS readonly = 1,
max_execution_time = 30, max_result_rows = 10000, result_overflow_mode = 'break'`, then
`GRANT SELECT ON <database>.* TO <user>` and `ALTER USER <user> SETTINGS PROFILE ro`. The server adds
`readonly=1` and the limits of the chart to every query anyway, so even a user with the right to write cannot
change data.

## Parameters

`MCP_DOCLING_MAX_MB` is the document size limit of `docling-serve`. The web search has two keys with two roles: `MCP_SEARCH_KEY` is the key of DeepSeek (a key of the `default` or `svip` group of `platform.deepseek.com`, an APIYI-like mirror works too) and `MCP_SEARCH_URL` is its address (an `https://` address, `https://api.deepseek.com` by default). The DeepSeek key is a secret: it comes from the environment of the installer or from `MCP_SEARCH_KEY_FILE`, never as a line of `local.env` (that is refused), it is never printed by `creds` and it never reaches the values or the logs. The second key is the platform key of the server: `install` generates it into the secret `mcp-search-key`, and `creds` prints it for the catalog; the two values are different. While `MCP_SEARCH=true` and neither the variable nor the Secret `mcp-deepseek-key` exists, `install` exits with code 2 before anything changes; a repeated `install` without the variable keeps the key of the cluster. A changed DeepSeek key is written to the secret `mcp-deepseek-key` on the next `install`, and the server restarts; the catalog item needs no change. A new platform key (the secret `mcp-search-key` was deleted) needs the catalog item updated from `creds`. Access keys of the other servers are generated on the first `install` and kept in secrets of the namespace `mcp`. With `MCP_DOCGEN=true`, `install` creates the secret `nabu-docs-preview` in the namespace `nabu` (addresses and keys of `doc-convert` and `docgen`) and restarts the Nabu `api` if the secret changed. Without it the office file preview is off.

Two tools of the search are allowed by default: `web_search` (a query up to 128 characters with the operators `site:`, `lang:`, `after:` inside; `count` 1–50; `need_content` for the page body) and `web_fetch` (one public page as Markdown). Every successful call costs $0.00075 at DeepSeek; a refused call costs nothing. After upgrading the chart from the SearXNG version, press **Check** on the catalog item and save it: the item still lists `searxng_web_search` and `web_url_read`, and until it is saved the agent sees no search tools at all.

## Adding to the Nabu catalog

`./installer creds` prints addresses and keys. In the Nabu admin area → Catalog → MCP server:

- **Documents**: address `http://docling-mcp.mcp.svc:8080/mcp`, platform, header `Authorization: Bearer <key>`. After the check, allow `convert_document_into_docling_document`, `export_docling_document_to_markdown`, `get_overview_of_document_anchors`, `search_for_text_in_document_anchors`, `get_text_of_document_item_at_anchor`, and mark the conversion argument `source` as a space file. Do not allow the other tools (listing and changing the cache, working with the server's disk).
- **Documents: creation**: `http://docgen.mcp.svc:8000/mcp`, platform, `Authorization: Bearer <key>`. After the check, allow all six tools and mark the arguments (`creds` prints them as a ready list):

  | Tool | What it does | Space file | Result path |
  |---|---|---|---|
  | `render_document` | Markdown → DOCX, PDF or PPTX; styled after a sample DOCX | `reference`, `images` (list) | `dest` |
  | `render_spreadsheet` | XLSX from a description of sheets: types, formulas, frozen panes, charts | `template` | `dest` |
  | `fill_template` | Fills a DOCX or XLSX template with data (`{{ … }}`, loops `{%tr … %}`) | `template` | `dest` |
  | `edit_document` | Edits DOCX and PPTX (replaces text and keeps the styling) and XLSX (cells, rows, sheets) | `source` | `dest` |
  | `convert` | DOCX/XLSX/PPTX → PDF, DOC/XLS/PPT → OOXML, HTML or a `.zip` with `index.html` → PDF | `source` | `dest` |
  | `pdf_tools` | PDF: merging, splitting into parts (`.zip`), rotating and extracting pages | `sources` (list) | `dest` |

  The file limit is 25 MB and the result limit is 50 MB. Mark all six tools as writing only to the space: in mail threads they run without a confirmation (overwriting a file asks for one).
- **Web search**: `http://search.mcp.svc:3000/mcp`, platform, `Authorization: Bearer <key>` (the same key is the DeepSeek key). After the check, allow `web_search` and `web_fetch`; an item saved before the update still lists the old tools, so press **Check** and save it again.
- **Jira**: `http://jira.mcp.svc:8000/mcp`, personal. For Cloud — OAuth: authorize and token addresses from
  `creds`, the client id and secret of the Atlassian app, the cloud id from the app page, the read scopes. For
  Data Center — the kind of access «token», the hint of `creds` says what to paste. After the check, allow the
  read tools `creds` prints (the `jira_get_*` and `jira_search*` set).
- **Confluence**: `http://confluence.mcp.svc:8000/mcp`, personal, as Jira: the same app of Atlassian Cloud or a
  personal access token of Data Center. Allow the `confluence_get_*`, `confluence_search*` and
  `confluence_list_page_templates` set.
- **GitLab**: `http://gitlab.mcp.svc:8000/mcp`, personal, the kind of access «token», header `Private-Token`
  and an empty prefix: the token is sent as it is. Each user makes a personal access token with the scope
  `read_api` in *User settings → Access tokens*. Allow the read tools of the server: `creds` and the catalog
  print none, the item is marked read-only and the server hides the write tools itself.
- **ClickHouse**: `http://clickhouse.mcp.svc:8000/mcp`, personal, the kind of access «token»: the users paste
  `login:password` of their ClickHouse user in one field. The server has `run_query`, `list_databases` and
  `list_tables`.
- **Yandex Mail**: `http://yandex-mail.mcp.svc:8000/mcp`, personal, OAuth: authorize `https://oauth.yandex.ru/authorize`, token `https://oauth.yandex.ru/token`, the ClientID and Client secret of the Yandex app, scopes `mail:imap_ro login:email`. All tools of this server only read. The entry is checked with the administrator's personal access, so connect it under Connections first. To make Yandex Mail a source of the communications memory, in the Nabu admin area → Communications memory, choose the adapter `mail` for the entry and turn on Source. The entry must allow `list_folders`, `search_messages` and `read_thread`. The `mail` adapter is common for IMAP mail: another provider with OAuth for IMAP is another deployment of `imap-mcp` with its own `IMAP_HOST`, `USERINFO_*` and `WEB_LINK`.

## The Yandex OAuth app for Yandex Mail

At [oauth.yandex.ru](https://oauth.yandex.ru), create an app of the type **For user authorization**. Do not use the type for API access or debugging: its Redirect URI is always `https://oauth.yandex.ru/verification_code` and cannot change, so the code shows on the Yandex page and never reaches Nabu. The app type cannot change after creation. The platform is Web services, and the Redirect URI is the OAuth callback of the entry from the Nabu catalog form (`https://<Nabu api>/api/v1/oauth/callback/<entry id>`). For data access, choose access to the email address (`login:email`) and, under other permissions, reading mail over IMAP (`mail:imap_ro`). With `mail:imap_ro`, Yandex itself forbids changing the mailbox. The server also opens folders read-only and does not mark messages as read. IMAP access to the mail must be on:

- *in the mailbox* (personal and in Yandex 360): the user opens the Yandex Mail settings, section Mail clients, block on allowing access to the mailbox through mail clients, and turns on access from the server imap.yandex.ru over IMAP and app passwords and OAuth tokens;
- *in a Yandex 360 organization*: an administrator can forbid employees mail clients or third-party apps through security policies at [admin.yandex.ru](https://admin.yandex.ru), and then must allow them (or the Nabu app). Item names depend on the plan and the console version, so check the Yandex 360 for Business help.

While access is off, the tools answer with an error saying what to turn on.
