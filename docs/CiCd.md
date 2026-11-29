# CI/CD Pipeline

This document describes the continuous integration pipeline of **Game Studio**. It runs on GitHub Actions, checks every change, builds the Docker image of every service, and starts the whole stack once to see that it comes up.

The pipeline **does not deploy**. Its output is a verified set of images. A release workflow can publish those images to a registry, which is the point where a real deployment would begin.

## 1. Files

| File | Purpose |
|---|---|
| `.github/workflows/ci.yml` | Runs on every push to `main`, every pull request and on demand |
| `.github/workflows/release.yml` | Runs when a version tag such as `v1.0.0` is pushed. Publishes the images |
| `.github/dependabot.yml` | Weekly update pull requests for Composer packages, the Dockerfile and the actions |
| `scripts/smoke.sh` | Checks an already running stack. Also usable on your own machine |
| `.dockerignore` | Keeps `.git`, `.env`, `vendor/` and SQLite files out of the build context |

## 2. What the CI workflow does

```text
 push / pull request
        |
        v
  changes  ------------------------------+
  (which services changed?)               |
        |                                 |
        +--> shared ----------------------+
        |    (studio/core package)        |
        |                                 v
        +--> quality (one job per service) --+--> docker-build (one job per service)
        |                                    |
        |                                    +--> compose-smoke (whole stack)
        v
   ci-result  (single pass / fail for branch protection)
```

| Job | What it checks |
|---|---|
| `changes` | Decides which services are affected. A change inside `services/team-service/` checks only team-service. A change in `shared/`, `docker/`, `gateway/`, `docker-compose.yml` or the pipeline itself checks all four services |
| `shared` | `composer validate` and a PHP syntax check of the shared package |
| `quality` | For each changed service: `composer.lock` is committed, `composer validate` (also detects a lock file that is out of date), `composer install`, `composer audit` (known vulnerabilities in dependencies), PHP syntax check of every file, and `composer dump-autoload --strict-psr` (every class name and namespace matches its file path) |
| `docker-build` | Builds the **production** image (`--target prod`) of each changed service without pushing it, then starts it once to check that Composer dependencies, the shared package, `pdo_mysql` and `pdo_sqlite` are present |
| `compose-smoke` | Builds the development images, installs dependencies, starts MariaDB, Redis, all services, workers and the gateway, runs every migration, validates the nginx configuration, and calls `scripts/smoke.sh` |
| `ci-result` | One final job that fails if any other job failed. Use this as the only required check |

The smoke check calls the four `/health` endpoints, the list endpoint of every service through the gateway, one report, and one unknown id that must return 404. It checks that the system is wired correctly. It is not a test suite.

## 3. Pipeline behaviour

- **Parallel and independent.** Services are checked in parallel with `fail-fast: false`, so one failing service does not hide problems in the others.
- **Cancel outdated runs.** A new push to the same branch cancels the previous run.
- **Caching.** Composer downloads and Docker layers are cached between runs.
- **No secrets.** The CI workflow needs no secrets and pushes nothing. The release workflow uses the automatic `GITHUB_TOKEN`.
- **Documentation-only changes** change no service, so no checks run and `ci-result` passes.

## 4. Release workflow

Pushing a tag builds and publishes the production images of all four services to the GitHub Container Registry (`ghcr.io`). It deploys nothing.

```bash
git tag v1.0.0
git push origin v1.0.0
```

Each image is published as `ghcr.io/<owner>/game-studio-<service>` with these tags: `1.0.0`, `1.0` and the commit hash (`sha-...`). The owner name is lower-cased automatically, because registries require lowercase names.

## 5. One-time setup on GitHub

1. Push the repository to GitHub, with the `.github` folder.
2. **Commit every `composer.lock`** (in all four services). The pipeline fails when one is missing. Dependencies must be installed from the lock file so builds are reproducible.
3. Make sure `.env.example` exists and its database passwords match `docker/mariadb/init/01-databases.sql`. The smoke job copies it to `.env`.
4. Go to **Settings > Branches > Add rule** for `main`:
   - require a pull request before merging
   - require status checks to pass, and select only **CI result**
5. For the release workflow: **Settings > Actions > General > Workflow permissions** must allow the workflow to write packages (the workflow requests `packages: write`).

Why only `CI result`? The jobs for individual services only exist when that service changed, and a required check that never appears blocks the pull request forever. `CI result` always runs.

Add this badge to the README, with your own owner and repository name:

```markdown
![CI](https://github.com/<owner>/<repository>/actions/workflows/ci.yml/badge.svg)
```

## 6. Dockerfile requirement

The `prod` stage changes the owner of the `storage` folder. Git does not store empty folders, so on GitHub that folder does not exist and the production build would fail. The `prod` stage must create it:

```dockerfile
FROM base AS prod
ARG SERVICE
COPY --from=vendor /app /app
RUN mv "$PHP_INI_DIR/php.ini-production" "$PHP_INI_DIR/php.ini" \
 && mkdir -p /app/services/${SERVICE}/storage/cache \
 && chown -R www-data:www-data /app/services/${SERVICE}/storage
HEALTHCHECK --interval=30s --timeout=3s CMD curl -fs http://localhost/health || exit 1
```

`storage/cache` is where the PHP-DI container cache is written when `APP_ENV=production`.

## 7. Running the same checks on your own machine

```bash
# the quality checks of one service
cd services/team-service
composer validate --no-check-publish
composer audit --abandoned=report
find . -path ./vendor -prune -o -name '*.php' -print0 | xargs -0 -n1 php -l | grep -v '^No syntax errors'
composer dump-autoload --optimize --strict-psr

# the production image of one service
docker build -f docker/php/Dockerfile --target prod --build-arg SERVICE=team-service -t team-prod .

# the smoke check against your running stack
./scripts/smoke.sh
```

## 8. Troubleshooting

| Symptom | Cause and fix |
|---|---|
| `composer.lock is missing` | Run `composer install` in that service and commit `composer.lock` |
| `lock file is not up to date` | `composer.json` was changed without updating the lock. Run `composer update <package>` and commit both files |
| `--strict-psr` reports a class in the wrong file | The namespace or class name does not match the file path. Rename to match `App\...` and `src/...` exactly, including capitals |
| Image build fails at `chown ... storage` | The `prod` stage is missing the `mkdir -p` shown in section 6 |
| Image check prints `image broken` | The shared package is missing from the image. If the path repository symlink is not copied, add `"options": {"symlink": false}` to the `studio/core` repository in the service's `composer.json` |
| Smoke job: MariaDB access denied | The passwords in `.env.example` do not match the SQL init script |
| Smoke job: `readonly database` in sales-service | The `chown` step before the sales migration was removed. The migration must run as `www-data` |
| Smoke job times out waiting | A container is crashing. The `Show logs when something failed` step prints the last 100 log lines of every container |
| A required check stays "Expected" forever | You required a per-service job instead of `CI result` |
| Release fails to push | The package permission is missing. Check section 5, step 5 |

## 9. Known limitations and possible additions

- **No automated tests.** The project has none, so the pipeline checks syntax, dependencies, autoloading, image builds and wiring only. A business logic error is not caught.
- **No code style or static analysis.** PHPStan and PHP-CS-Fixer are not installed in the services. Add them with `composer require --dev` and put `vendor/bin/phpstan analyse` in the `quality` job when you want them.
- **No image vulnerability scan.** A Trivy step in `docker-build` is a good next addition.
- **No deployment.** The pipeline ends with published images. A deployment workflow, for example to a server or Kubernetes, would use those images.
- **Dependabot and the shared package.** Services require `studio/core` from a path repository. If Dependabot fails to update a service, check its log for the path repository message.