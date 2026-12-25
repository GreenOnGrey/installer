# Updates

Each release of the installer is a tested set of versions: the stand, the products and the MCP servers, pinned in [`config/versions.env`](../config/versions.env). The set holds only versions that already run on our own production.

## Update to a new release

Back up the built-in storages first ([resources.md](resources.md#backups)): an update has no rollback. Then:

```sh
mv installer installer.previous   # unpack into a clean directory: files a release removed must not stay
curl -fsSL https://github.com/GreenOnGrey/installer/releases/latest/download/installer.tar.gz | tar xz
./installer/installer update
```

The config file `/etc/greenongrey/installer.env` stays where it is, and secrets stay in the cluster. A config file inside the old directory (`config/local.env`) has to be copied over. `installer.previous/logs/` keeps the logs of earlier runs.

`update`:

1. checks the stand. With a problem it stops with code `15` and changes nothing;
2. shows the plan: each service and Nabu plugin with its installed and target version, and a reminder about backups;
3. asks for confirmation. Without a terminal `--yes` is required; `--dry-run` only shows the plan;
4. removes all pins (below) and runs the whole `install` with the versions of this release.

A failed service stops the update. Nothing is rolled back. The JSON result lists what was `updated`, what `failed` and what was `skipped`. Fix the cause and run `update` again.

## Nabu plugins on an old installation

The memory plugin owns the memory tables of an old Nabu: the installer copies them out of the core
database before the core contract migration drops them. To install the plugins onto an old
installation that still keeps memory in the core database:

1. Put the plugins into the config file `/etc/greenongrey/installer.env` and turn the one-off
   migration on:

   ```sh
   NABU_PLUGINS=memory,dashboards
   NABU_PLUGIN_MIGRATE_DATA=true
   ```

2. Run `./installer/installer update`. The installer first creates the plugin database and rolls out
   the memory plugin: `bin/nabu-deploy` pauses the old memory tasks and the core `api` and `worker`,
   the chart hooks `migrate-data` and `verify-data` copy and verify the tables, and then the core is
   scaled back. Only after the copy is verified does the installer update `nabu-core` and `nabu-web`
   (their contract migration `0045` removes the old tables) and roll out the other selected plugins.
   A failed copy or checksum stops the update before the core changes; the old tables stay intact.
3. After a successful update set `NABU_PLUGIN_MIGRATE_DATA=false` (or remove the line) and run
   `./installer/installer update` again if other changes are needed. Fresh installations and stands
   already migrated leave the switch off.

## Resources of the profile

When the profile has other resources than the configuration, the plan names the difference and `update` asks whether to apply the configured CPU and memory: the stand stops and starts again, while its existing container, profile directory and data stay ([minikube.md](minikube.md#size-of-the-profile)). `--resize` answers yes without a question; without a terminal and without `--resize` the profile keeps its resources and the checks show a warning. The same question is asked by `install`. The recorded `MK_DISK` is not changed by a resize. Back up first: a failure after the restart is not rolled back automatically.

## One service

```sh
./installer/installer update nabu-core                 # to the version of this release
./installer/installer update nabu-core --to v0.3.6     # to another version: a pin
```

Services: `nabu-asr`, `nabu-core`, `nabu-web`, `hammurapi-core`, `hammurapi-web`, `mcp-servers` (a chart version `X.Y.Z`). Only that service rolls out, and then the checks of the stand run. `nabu-asr`, the recogniser, rolls out before `nabu-core`, which calls it.

A version given with `--to` is a **pin**. `install` keeps it and `status` shows it. `update <service>` without `--to` removes the pin of that service, and `update` without a service removes all of them. A pin is stored only after its rollout succeeded.

A version key in the config file of the machine (`config/local.env`) is refused with code `2`, and every such key is named: the versions of the set are not set per machine, so a stale pin cannot make a rollout differ from this release. Remove those lines — a pin is `update <service> --to vX.Y.Z`:

```sh
sed -i -E '/^[A-Z_]+_VERSION=/d; /^[A-Z_]+_CHART_VERSION=/d' config/local.env
```

## Going back

A version below the running one may need a database the old version cannot read. A product allows going back only through the annotation `greenongrey.tech/downgrade-safe-to: vX.Y.Z` of its chart: any version from it up is safe. Without the annotation, or below it, `update` refuses with code `2` and changes nothing.

This applies to `update` without a service too: after a pin above the set, returning to the set is going back.

## Production of a product

The CI of each product rolls its tags out to our production directly; an installer release is not needed for that. After a successful rollout, `deploy-component.yml` of `nabu` and `hammurapi` calls [`version-pr.yml`](../.github/workflows/version-pr.yml) of this repository. It opens a PR that moves the version in `config/versions.env`, with the agent Pi and the chart the component ran with, so the set follows what runs on production. `versions-auto-merge.yml` turns on auto-merge of such a PR with the token of the App, and GitHub merges it once the required checks of `main` pass; a commit pushed to the branch by anybody else turns auto-merge off, so a person reviews it. Without Allow auto-merge in the settings of the repository the PR waits for a person; the protection of `main` must not require branches to be up to date. A tag of the installer is still a decision of its own: it publishes the release that users download. Whenever `config/versions.env` changes on `main`, by a merged PR or by hand, `versions-rebuild.yml` makes each open one that now conflicts with `main` anew from it, since two PRs often change neighbouring lines, and closes those whose version the set already has. Commits added by hand to these branches are lost. A component deployed by its own CI is left alone by `install` and `update`, which list it in `skipped`.
