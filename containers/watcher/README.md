# Watcher containers

The watcher runs in Docker Compose with a `dind` sidecar (`compose.yaml`; see
`docs/runbooks/compose-watcher.md`). Station and builder containers start
inside `dind`.

## What is running

Every station and builder container is named
`factory-<kind>-<repo>-<issue-or-pr>-<UTC time>` and carries the labels
`factory.station=1`, `factory.kind`, `factory.repo`, `factory.ref`,
`factory.provider`, `factory.model` and `factory.started`. To see the job, how
long it has run and its model:

```sh
docker compose exec dind docker ps --format 'table {{.Names}}\t{{.RunningFor}}\t{{.Label "factory.model"}}'
```
