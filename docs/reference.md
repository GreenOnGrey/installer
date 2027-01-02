# Reference

Commands, parameters, exit codes and the JSON result of `./installer`. The defaults live in [`config/defaults.env`](../config/defaults.env) and the pinned versions in [`config/versions.env`](../config/versions.env). `tests/unit/docs.bats` checks that every key of `defaults.env` and every exit code appears in this page.

## Commands

| Command | What it does |
|---|---|
| `./installer` | The wizard. It needs a terminal: without one, code `2` and the help. It writes the config file, then runs `install --config` with it ([quickstart.md](quickstart.md)) |
| `./installer install [--config <file>] [--resize]` | Installs and deploys. In a terminal it asks for the required values it lacks (see below). A repeated run brings the install to the configuration and keeps data and passwords. `up` is a hidden synonym |
| `./installer update [<service>] [--to <version>] [--dry-run] [--yes] [--resize]` | Brings the install to the versions of this release, or one service to a version of its own; asks for missing values in a terminal as `install` does ([update.md](update.md)) |
| `./installer status [--json]` | Cluster, releases, pods, deployed version, pins, checks, requested memory |
| `./installer creds [--json]` | Addresses, secret names, usernames and passwords of storages, Grafana and MCP servers |
| `./installer uninstall [--yes]` | Removes what the installer installed. External storages and their data stay. `down` is a hidden synonym |
| `./installer help` | The help |

Services of `update`: `nabu-asr`, `nabu-core`, `nabu-web`, `hammurapi-core`, `hammurapi-web`, `mcp-servers`.

`install` and `update` in a terminal ask for exactly the required values the configuration lacks, so a run that failed for a missing secret does not need the whole wizard again. A secret is read without echo, stays in the environment of the run and is kept in the cluster after a successful install; other answers are written into the config file. Without a terminal the run prints every missing value and exits with code `2`.

| Flag | Commands | Meaning |
|---|---|---|
| `--config <file>` | all | The config file. Without it: `$INSTALLER_CONFIG`, then `/etc/greenongrey/installer.env` if it exists, then `config/local.env` |
| `--yes` | `update`, `uninstall` | No confirmation; required without a terminal |
| `--dry-run` | `update` | Shows the plan, changes nothing |
| `--resize` | `install`, `update` | Applies `MK_CPUS` and `MK_MEMORY` to the existing minikube docker container and synchronizes its profile without deleting data: the stand stops and starts again; `MK_DISK` stays unchanged ([minikube.md](minikube.md#size-of-the-profile)) |
| `--to <version>` | `update <service>` | Pins the service: `vX.Y.Z`, or `X.Y.Z` for `mcp-servers` |
| `--json` | `status`, `creds` | One JSON document |
| `--verbose` | all | Prints the commands being run |
| `--no-color` | all | No colors (automatic when the output is not a terminal) |

## Configuration

Priority, lowest first: `config/defaults.env`, the config file, environment variables, flags. [`config/local.env.example`](../config/local.env.example) is an example of a config file. Secrets never go in the config file: a secret written there stops the run with code `2`. Give a secret as an environment variable or as `<KEY>_FILE`, the path of a file that holds it. `install` keeps secrets in the cluster, so later runs need them only to change them ([security.md](security.md)).

The versions of [`config/versions.env`](../config/versions.env) never go in the config file either. They are the tested set of the release and change only through a pull request, so an install or a rollout of any tag is reproducible: the run stops with code `2` and names every version key it found there. Pin one service with `update <service> --to vX.Y.Z` ([update.md](update.md)); an environment variable of one run is the escape hatch.

### Target and machine

| Key | Default | Meaning |
|---|---|---|
| `INSTALL_TARGET` | `minikube` | `minikube`: this machine. `external`: an existing cluster ([external-kubernetes.md](external-kubernetes.md)) |
| `KUBE_CONTEXT` | empty | The kubeconfig context of `external`; required there. Empty on minikube: the context of the profile |
| `MK_PROFILE` | `greenongrey` | The minikube profile |
| `MK_CPUS` | `3` | CPUs of the profile, applied when it is created or with `--resize` |
| `MK_MEMORY` | `12g` | Memory of the profile (`g` or `m`), applied when it is created or with `--resize` |
| `MK_DISK` | `60g` | Disk of the profile, applied when it is created |
| `HOST_MIN_CPUS` | `4` | Machine minimum checked before installing |
| `HOST_MIN_MEMORY_GB` | `15` | Machine minimum, GB |
| `HOST_MIN_DISK_GB` | `80` | Free disk minimum, GB |
| `UNIT_PREFIX` | `greenongrey` | Prefix of the systemd units `<prefix>-stand` and `<prefix>-ingress-forward` |
| `STAND_AUTOSTART` | `true` | The stand starts after a reboot and stops cleanly at shutdown ([minikube.md](minikube.md)) |
| `IMAGE_GC_HIGH` | `85` | Image disk usage, %, above which kubelet removes unused images |
| `IMAGE_GC_LOW` | `80` | Usage, %, it removes them down to |
| `IMAGE_GC_MAX_AGE` | `336h` | An unused image older than this is removed in any case |
| `REGISTRY_MIRRORS` | empty | Pull-through mirrors of image registries for minikube, space-separated `<registry>=<URL>`, such as `docker.io=https://mirror.example.com` ([minikube.md](minikube.md#registry-mirrors)) |
| `LOCK_FILE` | `/var/lock/installer.lock` | Blocks a second run on the machine (code `17`) |
| `HELM_TIMEOUT` | `10m` | Timeout of a release |
| `CHECK_TIMEOUT` | `5m` | Timeout of the checks |

### Namespaces, retention, volumes

| Key | Default | Meaning |
|---|---|---|
| `NS_STORAGES` | `storages` | Storages and their `*-conn` secrets |
| `NS_OBSERVABILITY` | `observability` | Metrics, logs, Grafana |
| `NS_STATE` | `installer` | State of the install: version, pins, products, MCP settings |
| `NS_MCP` | `mcp` | MCP servers |
| `OBSERVABILITY` | `true` | `false` installs no metrics, logs or Grafana and removes them |
| `VM_RETENTION` | `7d` | Metrics retention |
| `VL_RETENTION` | `3d` | Logs retention |
| `VM_STORAGE` | `10Gi` | Volume of metrics |
| `VL_STORAGE` | `10Gi` | Volume of logs |
| `GRAFANA_STORAGE` | `1Gi` | Volume of Grafana |
| `GRAFANA_LOCAL_PORT` | `3000` | Local port of the Grafana tunnel in hints |
| `KAFKA_STORAGE` | `10Gi` | Volume of the built-in Kafka |
| `PG_STORAGE` | `10Gi` | Volume of the built-in Postgres |
| `S3_STORAGE` | `10Gi` | Volume of the built-in S3 |

### Storages

Built-in or external, each on its own ([resources.md](resources.md)).

| Key | Default | Meaning |
|---|---|---|
| `POSTGRES_MODE` | `internal` | `internal` or `external` |
| `KAFKA_MODE` | `internal` | `internal` or `external` |
| `S3_MODE` | `internal` | `internal` or `external` |
| `PG_DATABASE` | `hammurapi` | Database of the built-in Postgres |
| `PG_USER` | `hammurapi` | Its owner |
| `S3_BUCKET` | `hammurapi` | Bucket of Hammurapi (built-in or external) |
| `S3_BUCKET_NABU` | `nabu` | Bucket of Nabu |
| `S3_REGION` | `us-east-1` | Region |
| `POSTGRES_HOST`, `POSTGRES_PORT`, `POSTGRES_DATABASE`, `POSTGRES_USER`, `POSTGRES_SSLMODE` | — | External Postgres; all required |
| `POSTGRES_PASSWORD` | secret | External Postgres |
| `KAFKA_BOOTSTRAP`, `KAFKA_SECURITY_PROTOCOL` | — | External Kafka: `host:port,…` and `PLAINTEXT` or `SASL_SSL` |
| `KAFKA_SASL_MECHANISM`, `KAFKA_USERNAME` | — | With `SASL_SSL`: `PLAIN`, `SCRAM-SHA-512` or `OAUTHBEARER`, and the user |
| `KAFKA_PASSWORD` | secret | With `SASL_SSL` |
| `S3_ENDPOINT`, `S3_PATH_STYLE` | — | External S3: the `http(s)://` address and `true` for path-style addresses |
| `S3_ACCESS_KEY`, `S3_SECRET_KEY` | secrets | External S3 |

### Public access and domain

| Key | Default | Meaning |
|---|---|---|
| `PUBLIC_ACCESS` | `false` | `true` publishes the products and Grafana over HTTPS; the products require it |
| `PUBLIC_BASE_DOMAIN` | empty | The domain. Empty on minikube: `<IP>.sslip.io`. Required on `external` |
| `PUBLIC_DNS_CHECK` | `true` | On minikube, each host must resolve to the machine (code `19`); `false` behind a proxy |
| `PUBLIC_IP` | empty | The external address of the machine; empty: detected. With `TLS_TERMINATION=external`, the address of the load balancer, which the DNS check compares the hosts with |
| `HAMMURAPI_WEB_HOST` | `hammurapi` | Host of the site of Hammurapi |
| `HAMMURAPI_API_HOST` | `hammurapi-api` | Host of its API |
| `ISHTAR_WEB_HOST` | `ishtar` | Host of the site of Ishtar |
| `ISHTAR_API_HOST` | `ishtar-api` | Host of its API |
| `PUBLIC_EXTRA_HOSTS` | `nabu nabu-api` | Other hosts of the certificate; the wizard sets those of the products |
| `CERT_NAME` | `greenongrey-public` | The shared certificate of the built-in ingress |
| `TLS_TERMINATION` | `ingress` | `ingress`: TLS on the ingress, with certificates of Let's Encrypt or of `ACME_ISSUER`. `external`: a load balancer in front terminates TLS and sends HTTP to port 80; no cert-manager, no certificates ([external-kubernetes.md](external-kubernetes.md#tls-on-a-load-balancer)) |
| `TLS_PROXY_CIDRS` | empty | With `TLS_TERMINATION=external` and the built-in Traefik: addresses or CIDRs of the load balancer, comma-separated; Traefik trusts their `X-Forwarded-*` only |
| `ACME_EMAIL` | empty | Address for Let's Encrypt; required with the built-in ingress and TLS on it |
| `ACME_ISSUER` | `letsencrypt` | `letsencrypt` or `letsencrypt-staging`; with `INGRESS_MODE=external`, a `ClusterIssuer` of the cluster |
| `INGRESS_MODE` | `internal` | `internal`: Traefik and cert-manager (and MetalLB on minikube). `external`: those of the cluster |
| `INGRESS_CLASS` | `traefik` | The ingress class; with `external`, an existing one |
| `METALLB_RANGE` | empty | Address pool of MetalLB on minikube; empty: `.200`–`.209` of the minikube subnet |
| `GRAFANA_AUTH` | empty | Grafana sign-in: `admin` (local administrator only), `github`, or `oidc` (any OpenID Connect provider, such as Keycloak). Empty derives it from the settings below; it needs `PUBLIC_ACCESS=true` and `OBSERVABILITY=true` |
| `GRAFANA_GITHUB_CLIENT_ID` | empty | GitHub OAuth app of Grafana sign-in; callback `https://grafana.<domain>/login/github` |
| `GRAFANA_GITHUB_CLIENT_SECRET` | secret | Its secret |
| `GRAFANA_GITHUB_ORG` | `GreenOnGrey` | Only its members sign in to Grafana through GitHub |
| `GRAFANA_OIDC_ISSUER` | empty | OIDC issuer, `https://…`; the endpoints come from its `.well-known/openid-configuration` |
| `GRAFANA_OIDC_CLIENT_ID` | empty | OIDC client of Grafana; empty with `GRAFANA_OIDC_REUSE=true` uses the client of the products |
| `GRAFANA_OIDC_CLIENT_SECRET` | secret | Its secret (not used when the client of the products is reused) |
| `GRAFANA_OIDC_REUSE` | `true` | Use the OIDC client of the products for Grafana; add `https://grafana.<domain>/login/generic_oauth` to its redirect URIs |
| `GRAFANA_OIDC_NAME` | `Single sign-on` | The name on the sign-in button |
| `GRAFANA_OIDC_SCOPES` | `openid profile email groups` | Scopes of the OIDC client, space-separated |
| `GRAFANA_OIDC_ALLOWED_DOMAINS` | empty | Only users with e-mail addresses in these domains, comma-separated; empty for any |

### Products

[products.md](products.md) explains each of them.

| Key | Default | Meaning |
|---|---|---|
| `PRODUCTS` | `nabu` | `nabu`, `nabu,hammurapi`, `nabu,ishtar`, `hammurapi` (with `NABU_MODE=external`), or empty for the stand only |
| `NABU_MODE` | `internal` | `external`: Hammurapi connects to another Nabu |
| `NABU_URL`, `NABU_CLIENT_ID` | empty | That Nabu: the `https://` address of its API and the client of Hammurapi |
| `NABU_CLIENT_SECRET` | secret | The secret of that client |
| `AUTH_PROVIDER` | empty | `github` or `oidc` |
| `BOOTSTRAP_ADMINS` | empty | Logins or e-mails of the first administrators, comma-separated |
| `NABU_GITHUB_CLIENT_ID` | empty | GitHub OAuth app of Nabu |
| `NABU_GITHUB_CLIENT_SECRET` | secret | Its secret |
| `GITHUB_ALLOWED_ORG` | empty | Only members of this organization sign in |
| `OIDC_ISSUER`, `OIDC_CLIENT_ID` | empty | The OIDC client of all products |
| `OIDC_CLIENT_SECRET` | secret | Its secret |
| `OIDC_PROVIDER_NAME` | empty | The name on the sign-in button |
| `DEFAULT_LANGUAGE` | `en` | Language of new users |
| `DEFAULT_TIMEZONE` | `UTC` | Time zone of new users |
| `SPEC_LANGUAGE` | empty | Hammurapi: the language of the specifications, `ru` or `en`; empty — `DEFAULT_LANGUAGE` when it is `ru` or `en`, otherwise `en` |
| `BOOTSTRAP_LLM_API_KEY` | secret, optional | The model key of the first connection of Nabu |
| `HAMMURAPI_GIT_PROVIDER` | `github` | Where the repositories of Hammurapi live: `github` or `gitlab` |
| `HAMMURAPI_GITHUB_APP_ID`, `HAMMURAPI_GITHUB_CLIENT_ID` | empty | The GitHub App of Hammurapi |
| `ISHTAR_GITHUB_CLIENT_ID` | empty | OAuth App client id of Ishtar for GitHub sign-in |
| `HAMMURAPI_GITHUB_APP_PRIVATE_KEY` | secret | Its private key; usually `HAMMURAPI_GITHUB_APP_PRIVATE_KEY_FILE` with the `.pem` |
| `HAMMURAPI_GITHUB_CLIENT_SECRET` | secret | Its client secret |
| `ISHTAR_GITHUB_CLIENT_SECRET` | secret | OAuth App client secret of Ishtar for GitHub sign-in |
| `ISHTAR_NABU_CLIENT_SECRET` | secret | Secret of the client `ishtar` of Nabu when `NABU_MODE=external` |
| `HAMMURAPI_GITLAB_URL` | empty | `gitlab`: the address of GitLab; empty — `https://gitlab.com` |
| `HAMMURAPI_GITLAB_CLIENT_ID` | empty | `gitlab`: the OAuth application of Hammurapi in GitLab |
| `HAMMURAPI_GITLAB_CLIENT_SECRET` | secret | Its secret |
| `HAMMURAPI_GITLAB_BOT_TOKEN` | secret | `gitlab`: the token of the bot, scope `api`, a Maintainer of the project of specifications |
| `HAMMURAPI_SPEC_REPO` | empty | The repository of specifications: `owner/name` on GitHub, `group/project` (subgroups too) on GitLab |
| `NABU_PLUGINS` | — | Comma-separated Nabu plugins to install: `memory`, `dashboards`; empty — none. Each plugin is a separate service with its own database (FTR.NAB.PLG-0001) |
| `NABU_PLUGIN_MIGRATE_DATA` | `false` | Run the one-off data migration job of the memory plugin before the core rollout: copy the old memory tables from the core database to the plugin database and verify them |
| `NABU_ASR` | `true` | Speech recognition of Nabu, the chart `nabu-asr` with the lanes `live` (voice on the site and voice messages) and `batch` (recordings of meetings) |
| `NABU_ASR_ENGINE` | `whisper` | The engine of the live lane: `whisper` or `gigaam` |
| `NABU_ASR_MODEL` | `small` | The model of the live lane: a Whisper size (`tiny`…`large-v3-turbo`, `.en` and distil variants) or a GigaAM checkpoint (`v1_ctc`…`v4_rnnt`, `v3_e2e_*`); `GET /models` of the service lists them |
| `NABU_ASR_BATCH_ENGINE` | `whisper` | The engine of the batch lane: `whisper` or `gigaam` |
| `NABU_ASR_BATCH_MODEL` | `large-v3-turbo` | The model of the batch lane |
| `NABU_ASR_BATCH_REPLICAS` | `1` | Replicas of the batch lane: one meeting is recognised at a time per replica; keep `1`, the jobs of the lane live in the bucket |
| `NABU_ASR_JOBS` | `true` | A meeting is a job of the batch lane (FTR.NAB.MEM-0003): the worker submits the audio, then polls the job; the state lives in the bucket of the stand |
| `NABU_ASR_STREAM` | `false` | Live dictation of the site (FTR.NAB.CHAT-0007): a second model of the live lane; `false` — the site records the voice as a file, as before |
| `NABU_ASR_STREAM_ENGINE` | `gigaam` | The engine of the dictation: `whisper` has no streaming mode, `gigaam` has it |
| `NABU_ASR_STREAM_MODEL` | `v4_rnnt` | The model of the dictation; the dual-head `v4_*` checkpoints stream |
| `NABU_ASR_STREAM_CONTEXT_MS` | `640` | The look-ahead of a dictation: `160`, `320` or `640` ms |
| `NABU_ASR_STREAM_SESSIONS` | `2` | Dictations one replica serves at once; a further one is refused, and the site records a file |
| `NABU_SPACE_QUOTA` | `20GB` | The personal space of one user of Nabu, from `1GB` to `100GB`: files, voice and the audio of meetings. `nabu-core` applies it to every user at its start |
| `NABU_SKILLS_GIT_TOKEN` | secret, optional | The token of the repositories of the catalog of Nabu (`NABU_SKILLS_GIT_TOKEN_FILE` too): skills and contexts are cloned over HTTPS, a private repository needs read access (`read_repository` on GitLab, a PAT on GitHub). One host per installation, GitHub or GitLab; empty — public repositories only |
| `NABU_SANDBOX_CUSTOM_IMAGES` | `false` | Administrators may create sandbox profiles from custom images |
| `NABU_SANDBOX_IMAGE_PREFIXES` | empty | Allowed prefixes of those images, comma-separated, each ending with `/` |
| `NABU_SANDBOX_PULL_SECRETS` | empty | Registry secrets of the sandbox namespace |
| `NABU_MODEL_ADDRESS` | empty | Host or IPv4 address of the model in the company network; `install` resolves it into one `/32` per address. Agent pods and the collector of the communications memory reach the internet on 443 only |
| `NABU_MODEL_EGRESS` | empty | The networks of that model as comma-separated CIDRs, when a wider network is needed; wins over `NABU_MODEL_ADDRESS` |

### MCP servers

[mcp.md](mcp.md) has the details.

| Key | Default | Meaning |
|---|---|---|
| `MCP_DOCLING` | `false` | Document conversion |
| `MCP_SEARCH` | `false` | Web search |
| `MCP_YANDEX_MAIL` | `false` | Read-only Yandex Mail |
| `MCP_DOCGEN` | `false` | Creating and converting documents, office file preview |
| `MCP_DOCLING_MAX_MB` | `25` | Largest document of `docling-serve`, MB |
| `MCP_SEARCH_ENGINES` | — | Removed with SearXNG: the key in an old `local.env` is ignored |
| `MCP_SEARCH_KEY` | empty | DeepSeek key of the web search, required when `MCP_SEARCH=true`; a secret, so it comes from the environment or `MCP_SEARCH_KEY_FILE`, is never printed by `creds` and never goes to the catalog |
| `MCP_SEARCH_URL` | `https://api.deepseek.com` | Address of the DeepSeek API, `https://` only |
| `MCP_EGRESS_ALLOW` | empty | Networks of the company the MCP servers reach besides the internet, comma-separated CIDRs. The private ranges are closed to them: the list opens the networks in the network policy. The web search reads pages through DeepSeek and does not use the list |
| `MCP_JIRA` | `false` | Read-only Jira, personal access of each user |
| `MCP_JIRA_URL` | empty | The address of Jira, required when `MCP_JIRA=true` |
| `MCP_JIRA_AUTH_MODE` | `cloud` | `cloud` — users sign in through OAuth 2.0 (3LO); `dc` — Server/Data Center, a personal access token |
| `MCP_JIRA_CLOUD_ID` | empty | The cloud id of the Atlassian site, required for `cloud` |
| `MCP_CONFLUENCE` | `false` | Read-only Confluence, personal access of each user |
| `MCP_CONFLUENCE_URL` | empty | The address of Confluence, required when `MCP_CONFLUENCE=true` |
| `MCP_CONFLUENCE_AUTH_MODE` | `cloud` | `cloud` or `dc`, as for Jira |
| `MCP_CONFLUENCE_CLOUD_ID` | empty | The cloud id of the Atlassian site, required for `cloud` |
| `MCP_GITLAB` | `false` | Read-only GitLab, a personal access token with `read_api` |
| `MCP_GITLAB_URL` | empty | The address of the GitLab instance, required when `MCP_GITLAB=true` |
| `MCP_CLICKHOUSE` | `false` | Read-only `SELECT` queries, the login and password of each user |
| `MCP_CLICKHOUSE_HOST` | empty | The host of the ClickHouse HTTP interface, required when `MCP_CLICKHOUSE=true` |
| `MCP_CLICKHOUSE_PORT` | `8443` | The HTTP port of ClickHouse: `8443` for HTTPS, `8123` for HTTP |
| `MCP_CLICKHOUSE_SCHEME` | `https` | The scheme of that interface: `https` or `http` |
| `MCP_GREENPLUM` | `false` | Read-only Greenplum (`FTR.INFRA.MCPS-0002`): `SELECT`, the schema and the definition of a view, the login and password of each user |
| `MCP_GREENPLUM_HOST` | empty | The master of Greenplum, required when `MCP_GREENPLUM=true` |
| `MCP_GREENPLUM_PORT` | `5432` | The port of the PostgreSQL protocol of that master |
| `MCP_GREENPLUM_DATABASE` | `analytics_db` | The database Greenplum serves |
| `MCP_GREENPLUM_SSLMODE` | `prefer` | `disable`, `allow`, `prefer`, `require`, `verify-ca` or `verify-full`; the last two need `MCP_CA_SECRET` |
| `MCP_CA_SECRET` | empty | Secret of the namespace `mcp` with `ca.crt` of the company CA, mounted into the personal servers |

## Exit codes

| Code | Meaning |
|---|---|
| `0` | Success |
| `1` | Unexpected error |
| `2` | Wrong call or configuration; all missing parameters are named at once |
| `10` | The machine does not fit |
| `11` | A dependency is not installed or its checksum does not match |
| `12` | The cluster did not start or does not answer |
| `13` | A release was not deployed |
| `14` | An external resource is unreachable or does not fit |
| `15` | Checks failed |
| `16` | Cancelled |
| `17` | Another run is changing the install |
| `18` | The external cluster does not fit |
| `19` | DNS of the domain does not point to the machine |
| `20`–`29` | Codes of `bin/*-deploy`, the rollout of a product |

## JSON result

`install`, `update` and `uninstall` end stdout with one line of JSON on every exit:

```json
{"status":"ok","command":"install","code":0,"durationSeconds":412,"installerVersion":"v0.3.8","updated":[],"failed":[],"skipped":[],"diagnostics":null}
```

| Field | Meaning |
|---|---|
| `status` | `ok` or `failed` |
| `command` | `install`, `update` or `uninstall` |
| `code` | The exit code |
| `durationSeconds` | Duration of the run |
| `installerVersion` | The tag of this installer, or `dev` |
| `updated` | Components rolled out by this run |
| `failed` | Releases and components that failed |
| `skipped` | Components left alone: owned by their own CI, or not reached after a failure |
| `diagnostics` | On failure, the run log; `diagnostics/` sits next to it |

The log of each run is `logs/<time>/run.log` of the installer directory. The `diagnostics/` directory also holds `nodes.txt` (`kubectl describe nodes`) and, on minikube, `host-network.txt` (`ip_forward`, `nat/POSTROUTING`, `FORWARD`).

A release keeps the output of Helm in `helm-<release>.log` of the same directory, and the last lines of that
file go into `run.log` too: the reason of a failure is in the log of the run, not only in a file of a
machine that somebody has to find. A chart of a repository is downloaded into `.work/charts/` before it is
rolled out, three attempts with a pause between them: a download that does not pass stops the run with code
`13` and the answer of Helm, names the chart and its version, and leaves the release itself unrepeated —
its rollout keeps its own timeout. A chart that is already in `.work/charts/` is not downloaded again.
