# Definition of Done — Clavaris

✅ Approved (2026-09-07) — SDE-III review confirmed no substantive blocker remained (TD-PROC-002): every cross-referenced file/tool this checklist names (`coding-standards.md`, `git-workflow.md` §4/4a's SonarCloud Quality Gate, `pmd-ruleset.xml`, `check-doc-consistency.sh`, `MigrationDataPreservationTest.java`) exists and is live, not aspirational. §4's project-level gates (OpenID conformance, external security review, JobSeeker integration) are correctly described as still-pending, not falsely claimed done — no change needed there. Every future edit should re-open review status only on a real, unresolved gap, same posture as `security-architecture.md`'s own promotion note.

A change is done when **all** of the following hold — not merely "compiles and passes the tests I thought to write":

## 1. Every change

- [ ] Tests added/updated per `test-strategy.md`, including the ArchUnit hexagonal-dependency check passing.
- [ ] `mvn spotless:apply` run before committing — `mvn verify` fails on unformatted code, not just flags it (`coding-standards.md` §1).
- [ ] No new PMD violation (`mvn verify`, `pmd-ruleset.xml`) — a genuine false positive gets a targeted `@SuppressWarnings` with a comment, never a ruleset-wide exclusion to silence it.
- [ ] Comment added/updated per `coding-standards.md` §3 if the change encodes a business rule or architectural decision.
- [ ] No PII, credential, or token value introduced into logs (BR-DATA-01) — checked explicitly, not assumed.
- [ ] CI green: tests, dependency vulnerability scan, ArchUnit, Spotless, PMD.
- [ ] PR reviewed (even solo — see `git-workflow.md` §4) before merge to `master`, and the SonarCloud Quality Gate (`git-workflow.md` §4a) is green.

## 1a. Every change to a *documented decision* (new/amended ADR, renamed or redefined domain concept)

Added after ADR-0010 shipped with five other documents left contradicting it (`security-architecture.md`, `system-design-document.md`, `api-contract-overview.md`, `integration-design.md`, `first-vertical-slice-blueprint.md`) — this checklist item exists specifically because that class of bug is cheap to catch here and expensive to discover later:

- [ ] `grep` the repo for the old term/shape being replaced (e.g. an entity rename, a changed endpoint path, a resolved "open question") — every hit either updated or confirmed intentionally unrelated, not left stale by omission.
- [ ] Every document that references the changed ADR/concept by name or number is re-read, not just the primary domain/data-model doc.
- [ ] `./scripts/check-doc-consistency.sh` passes locally (also runs in CI, `git-workflow.md` §4) — catches the specific regressions already found once; add a new check to that script in the same PR if this change introduces another rename/redefinition class it doesn't yet cover.

## 1b. Every change touching database schema (a new or altered migration)

- [ ] New migration filename follows the timestamp convention (`data-model.md` §4) — never a sequential `V{n}` that could collide with another module's migration.
- [ ] If the migration **alters a table that can already hold rows** (rename, type change, split/merge, a drop with data implications): a `MigrationDataPreservationTest`-style test exists — seed data on the prior schema version, apply the migration, assert the data survived intact (`test-strategy.md` §3). A migration that only adds new, empty structures doesn't need this.
- [ ] `spring.jpa.hibernate.ddl-auto` stays `validate` — never changed to `update`/`create` to "make it work locally."
- [ ] An index added to a table that can already hold rows is `CREATE INDEX CONCURRENTLY` (a plain one blocks every writer for the build). Flyway runs such a migration non-transactionally by itself, no marker file, because `spring.flyway.postgresql.transactional-lock=false`; on a partitioned table build per partition, then attach. A failed concurrent build leaves an INVALID index, so start with `DROP INDEX CONCURRENTLY IF EXISTS`. `./scripts/check-nonblocking-indexes.sh` enforces it in CI; `-- blocking-index-ok: <reason>` waives one line (TD-FUT-039).
- [ ] A column that holds one value of a closed Java enum has a `CHECK` (added `NOT VALID`, validated in the next migration), and an enum that gains a value ships the migration that widens it (`data-model.md` §4; `ClosedSetConstraintsMigrationTest` fails when they drift).
- [ ] A migration file that already reached `master` is never edited, renamed, or deleted afterward — not even a comment-only tweak (`./scripts/check-migration-immutability.sh` enforces this in CI, `git-workflow.md` §4). Found live, 2026-09-16: two comment-only edits to an already-applied migration broke Flyway's checksum validation against pre-production's own database — every test database here is fresh/empty (Testcontainers), so nothing short of a real, long-lived environment could have caught it before this check existed. Need to fix something in an already-released migration? Add a new migration instead.
- [ ] A dependency added or bumped keeps `THIRD-PARTY-NOTICES.md` honest and its licence inside the policy: CI checks the image's SBOM against `infra/licences/licence-policy.json` (strong copyleft, AGPL, SSPL, BUSL, non-commercial and unlicensed Java libraries fail) and that every Java library is named in the notice file; regenerate it with `scripts/check-licences.py notices <sbom> > THIRD-PARTY-NOTICES.md` (ADR-0050).
- [ ] A bump of the Maven version in `.mvn/wrapper/maven-wrapper.properties` (Dependabot opens these) comes with its checksum line in `.mvn/maven-distribution.sha256`: `<version>=<sha256 of the .tar.gz>`, derived with `curl -fsSL <url with .zip replaced by .tar.gz> | sha256sum` and checked against the SHA-512 Apache publishes beside the archive, never copied from the pull request. Without it `scripts/check-maven-distribution.sh` fails in the documentation job and says which line to add; `scripts/fetch-maven.sh` (the image build and the e2e and mutation jobs) refuses an archive that does not match its line (TD-PROC-037).

## 2. Changes touching authentication, tokens, or sessions (identity-module)

- [ ] Corresponding row in `threat-model-stride.md` re-checked — does this change affect an existing mitigation, or introduce a new threat not yet modeled?
- [ ] If the change touches refresh token rotation, reuse detection, or password/token hashing: a dedicated security-specific test exists (`test-strategy.md` §3), not just a happy-path unit test.

## 3. Changes touching the OIDC/OAuth2 surface (client-registry-module)

- [ ] Change verified against the relevant OIDC/OAuth2 spec section, not just "consumer app worked in manual testing."
- [ ] `redirect_uris` matching logic, if touched, re-verified to still be exact-match only (BR-CLIENT-01).

## 4. Before v1 ships (project-level, not per-PR)

- [x] OpenID Foundation conformance test suite passed (`test-strategy.md` §4): Config OP, Basic OP and RP-Initiated Logout, 2026-11-20, no FAILED, results in `conformance-results/2026-11-20/` (a self-test, not a formal certification; see `openid-conformance-plan.md` §11).
- [ ] Known gaps in `threat-model-stride.md` §5 closed or explicitly risk-accepted in writing.
- [ ] External security review completed with zero open critical/high findings — this gate blocks real user traffic, not just a "should do eventually" item.
- [ ] JobSeeker completes a real end-to-end integration against a deployed Clavaris instance (`roadmap-and-release-plan.md` §2 exit criterion).
