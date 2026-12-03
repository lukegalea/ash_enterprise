# Runbook: operated journey runs

An operated run walks a journey in a real browser against a running deployment, as that deployment's own people
would, and the deployment records it as evidence for the controls the journey names. The deployment proves the run
and dates it; the runner only drives the browser (ADR 0086, amendment of 2026-12-02). This page covers preparing a
deployment for it, running it once, and running it on a schedule.

| Piece | What it is |
|---|---|
| The operated tenant | the organization `journeys` (`AshEnterprise.Journeys.OperatedTenant`): its own people, packs and key, and nobody else's |
| `mix ash_enterprise.journeys.operated.prepare` | creates what that tenant is missing, idempotently, and writes the credentials file |
| The credentials file | the administrator persona's API key and each persona's password, mode 0600, the only copy |
| `POST /api/journeys/operated/runs` and `.../runs/:id/finish` | begin and finish a run (`AshEnterpriseWeb.OperatedRunController`) |
| `mix ash_browser_tests.operated` | the runner: walks one journey in one locale and hands the deployment the manifest |

## What the deployment needs

- **`DEPLOYMENT_COMMIT`**, the commit it runs, 40 hex characters. A deployment that names none refuses to begin a run,
  and a run finished after the deployment moved to another commit is refused.
- **The operated tenant, prepared.** On the deployment's host, as the user the release runs as:

      mix ash_enterprise.journeys.operated.prepare --credentials /path/to/journeys-credentials.json

  It prints one line for each thing it created, or that nothing was missing. Running it again changes nothing. It
  writes only to the `journeys` organization, never chooses among other tenants, and refuses if one of its addresses
  (`journeys-<name>@example.com`) already belongs to a person in another tenant. A tenant that exists without its
  credentials file is refused: restore the file rather than mint new passwords. It issues a new key only when the live
  one has 14 days or fewer left, and revokes the older ones; the file is rewritten only when what it holds changed.
- **The packs, published.** Prepare installs the packs the journeys need as drafts. Publishing them is a person's act:
  sign in as the tenant's administrator (`journeys-admin@example.com`, the password is in the credentials file),
  publish each process, then each recipe. Until then a journey that expects a process task is refused at finish.

## Running it once

From a checkout at the commit the deployment runs, on a machine that can reach it:

    JOURNEYS_CREDENTIALS_FILE=/path/to/journeys-credentials.json \
    JOURNEYS_RUN_ID=operated-$(date -u +%Y%m%dT%H%M%SZ)-en \
      MIX_ENV=test mix ash_browser_tests.operated \
        --host AshEnterpriseWeb.E2E.JourneyHost \
        --base-url https://<host> \
        --journey revoke_a_leavers_access --locale en

The runner begins the run, signs each persona in through the sign-in form, walks the steps and finishes the run. It
exits 0 when the deployment recorded a pass, 1 for a recorded failure and 2 when the run errored or the deployment
refused it; the refusal's reasons are printed and kept on the run.

| The deployment answers | When |
|---|---|
| 401 | no key, or a key that is unknown, expired, revoked or owned by a deactivated person |
| 422 at begin | not the operated tenant, not its administrator persona, a journey this deployment does not run operated, another declaration or version, an unprepared binding, a run of the same journey and locale still open, or no `DEPLOYMENT_COMMIT` |
| 422 at finish | the run was already finished, or the caller is not the administrator persona that began it |
| 200 at finish, `refused` | finished after 30 minutes, another commit, journey, locale, version, declaration or environment, a step the deployment cannot prove from its audit rows, a task or record not as declared, or a run the evidence sink refuses |

## What it records

Begin records the deployment's clock, the commit, and the account of each persona and binding, and activates again
the leaver a previous run deactivated. Finish proves each step that acts from the central audit log: rows of the step's
action on its record, written between begin and finish by the step's persona and nobody else, one correlation id per
step, in the declared order. It reads each expected process task as it stands at finish, after one trigger sweep, and
each expected record as it is then.

- **Passed:** evidence for each control the journey names, dated at the deployment's finish time, with the manifest as
  the deployment completed it (its clock, each step's correlation id, the tasks it found). Its class is
  `EvidenceSink.environment_class(:operated, class)`: `:production` only in an audited deployment.
- **Failed:** a `:noncompliant` finding for each control, at the grain of the journey, locale and class.
- **Errored:** nothing; the run keeps the errors.
- **Refused:** nothing; the run keeps the reasons.

Each run is an `AshEnterprise.Journeys.OperatedRun` row in the operated tenant, readable by its administrator.

## On a schedule

Run each locale as its own job, once a day or as often as the controls' freshness needs, from a host that has a
checkout at the deployed commit, the browser the journeys lock pins, and the credentials file:

- Give every run its own `JOURNEYS_RUN_ID` (a timestamp and the locale). A second run with one id at one commit is a
  retry, and a retry is never evidence.
- Move the checkout to the deployed commit before each run, after a deploy, or the deployment refuses the run.
- Run prepare after each deploy as well: it changes nothing when nothing is missing, and rotates the key before it
  expires.
- Run one locale at a time: a run of a journey and locale refuses to begin while another is open.
- Keep the credentials file readable only by the user the job runs as, and never print it; the runner redacts every
  secret in it from what it reports.
- Treat exit 2 as a page for a person: the run reached no verdict, so the control got no fresher.

A host's own scheduler units and wrapper scripts belong with that host's operations, not in this repository.
