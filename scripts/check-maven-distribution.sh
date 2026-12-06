#!/usr/bin/env bash
# TD-PROC-037: the image build and the CI jobs that need Maven fetch it with scripts/fetch-maven.sh
# (retried, from three hosts, checked against a checksum) instead of letting ./mvnw download it from
# Maven Central, which failed a pull request with HTTP 429 and, on a cold cache, cannot be retried.
# That only holds while these stay true, none of which a build would notice until a cache next missed:
#   1. .mvn/maven-distribution.sha256 has a line `<version>=<64 hex digits>` for the version in
#      distributionUrl: the checksum fetch-maven.sh verifies the .tar.gz against. A Dependabot bump of
#      Maven changes distributionUrl and arrives without that line, so it fails HERE, in the documentation
#      job, with the line to add, instead of in the e2e job or the image build;
#   2. maven-wrapper.properties carries neither distributionSha256Sum (mvnw fetches the .tar.gz on Linux
#      and macOS and the .zip on Windows, so one value breaks it on one of them) nor a checksum key of our
#      own: Dependabot rewrites that file when it bumps Maven and drops every key it does not know, which
#      is how pull request 363 lost the checksum;
#   3. the Dockerfile fetches Maven with fetch-maven.sh, copies the checksum file into the layer that
#      does it, and builds with /opt/maven/bin/mvn, never with ./mvnw, which would download a second one,
#      unverified, into the cache mount;
#   4. no workflow runs ./mvnw: a job that needs Maven runs fetch-maven.sh and puts it on the PATH;
#   5. fetch-maven.sh itself looks the checksum up in that file and checks the archive against it.
# Static on purpose: checking the value against the real archive would make this job depend on the
# network it exists to stop depending on. fetch-maven.sh does that check, and its own test
# (test-fetch-maven.sh) proves it refuses an archive that does not match.
#
# Usage: check-maven-distribution.sh [repository-root]   Exit code 0 = clean; non-zero = see stderr.

set -uo pipefail
root="${1:-$(dirname "$0")/..}"
cd "${root}" || exit 1

props=".mvn/wrapper/maven-wrapper.properties"
dockerfile="app/Dockerfile"
fetch="scripts/fetch-maven.sh"
checksums=".mvn/maven-distribution.sha256"
status=0
complain() {
    echo "$1" >&2
    status=1
}

for required in "${props}" "${dockerfile}" "${fetch}" "${checksums}"; do
    [ -f "${required}" ] || { echo "missing ${required}" >&2; exit 1; }
done

version="$(sed -n 's#^distributionUrl=.*/apache-maven-\([0-9][0-9A-Za-z.\-]*\)-bin\.zip[[:space:]]*$#\1#p' "${props}" | head -n 1)"
if [ -z "${version}" ]; then
    complain "${props}: distributionUrl must point at .../apache-maven-<version>-bin.zip"
elif ! grep -Eq "^${version//./\\.}=[0-9a-f]{64}\$" "${checksums}"; then
    complain "${checksums}: no line '${version}=<64 hex digits>' for the Maven in ${props}. A bump of the Maven version needs its checksum derived and added (the header of that file says how); do not copy one from the pull request."
fi
if grep -Eq '^distributionSha256Sum=' "${props}"; then
    complain "${props}: distributionSha256Sum must not be set; mvnw would check one value against the .tar.gz on Linux/macOS and the .zip on Windows"
fi
if grep -Eq '^[A-Za-z]*(Sha256|sha256|SHA256)[A-Za-z0-9]*=' "${props}"; then
    complain "${props}: no checksum key belongs here, Dependabot deletes keys it does not know when it bumps Maven; put it in ${checksums}"
fi
if grep -Eq '^[[:space:]]*RUN[^#]*\./mvnw' "${dockerfile}" || grep -Eq '^[[:space:]]+[^#[:space:]].*\./mvnw[[:space:]]' "${dockerfile}"; then
    complain "${dockerfile}: build with /opt/maven/bin/mvn, not ./mvnw, which downloads its own unverified Maven"
fi
if ! grep -q '/opt/maven/bin/mvn' "${dockerfile}"; then
    complain "${dockerfile}: the build stage must run the Maven it fetched (/opt/maven/bin/mvn)"
fi
if ! grep -Eq '^[[:space:]]+bash /tmp/fetch-maven\.sh|fetch-maven\.sh /opt/maven' "${dockerfile}"; then
    complain "${dockerfile}: the Maven must be fetched with fetch-maven.sh, which retries and verifies it"
fi
# A COPY instruction, not any mention: the file name also appears in comments and in MAVEN_CHECKSUMS.
if ! grep -Eq '^COPY[[:space:]]+\.mvn/maven-distribution\.sha256[[:space:]]' "${dockerfile}"; then
    complain "${dockerfile}: must copy ${checksums} into the layer that fetches Maven, or fetch-maven.sh has no checksum to verify against"
fi
if ! grep -q 'maven-distribution.sha256' "${fetch}" || ! grep -q 'sha256sum -c' "${fetch}"; then
    complain "${fetch}: must look the checksum up in ${checksums} and check the archive against it"
fi
for workflow in .github/workflows/*.yml; do
    [ -f "${workflow}" ] || continue
    if grep -Eq '^[[:space:]]*(-[[:space:]]+)?(run:[[:space:]]+)?\./mvnw[[:space:]]|^[[:space:]]+\./mvnw[[:space:]]' "${workflow}"; then
        complain "${workflow}: runs ./mvnw, which downloads Maven from Maven Central with no retry; use scripts/fetch-maven.sh and put it on the PATH"
    fi
done

[ "${status}" -eq 0 ] && echo "OK: Maven is fetched with retries and a checksum everywhere it is needed (TD-PROC-037)."
exit "${status}"
