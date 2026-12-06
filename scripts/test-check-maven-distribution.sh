#!/usr/bin/env bash
# Tests check-maven-distribution.sh against a copy of the repository's own files, with each property
# it guards broken in turn, including the one pull request 363 hit: Dependabot rewriting
# maven-wrapper.properties to its three-line form with a newer version. Run by CI next to the check.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

check="$(pwd)/scripts/check-maven-distribution.sh"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
failures=0

fresh() {
    rm -rf "${work}/repo"
    mkdir -p "${work}/repo/.mvn/wrapper" "${work}/repo/app" "${work}/repo/scripts"
    cp .mvn/wrapper/maven-wrapper.properties "${work}/repo/.mvn/wrapper/"
    cp .mvn/maven-distribution.sha256 "${work}/repo/.mvn/"
    cp scripts/fetch-maven.sh "${work}/repo/scripts/"
    cp app/Dockerfile "${work}/repo/app/"
    mkdir -p "${work}/repo/.github/workflows"
    cp .github/workflows/*.yml "${work}/repo/.github/workflows/"
}

expect() { # expect <pass|fail> <description>
    "${check}" "${work}/repo" >/dev/null 2>&1
    local code=$?
    if { [ "$1" = pass ] && [ "${code}" -ne 0 ]; } || { [ "$1" = fail ] && [ "${code}" -eq 0 ]; }; then
        echo "FAIL: $2 (expected $1, exit ${code})" >&2
        failures=$((failures + 1))
    fi
}

fresh; expect pass "the repository as it is"

# What Dependabot does when it bumps Maven (pull request 363): rewrite the properties file to its own
# three-line form with the new version, keep nothing else. With the checksum in a file of its own the
# only thing the bump can lack is that version's line, and the guard says so.
dependabot_bump() { # dependabot_bump <version>
    printf 'wrapperVersion=3.3.4\ndistributionType=only-script\ndistributionUrl=https://repo.maven.apache.org/maven2/org/apache/maven/apache-maven/%s/apache-maven-%s-bin.zip\n' "$1" "$1" \
        > "${work}/repo/.mvn/wrapper/maven-wrapper.properties"
}

fresh; dependabot_bump 3.10.2
expect pass "a Dependabot bump to a version whose checksum is recorded (3.10.2 is)"

fresh; dependabot_bump 9.9.9
expect fail "a Dependabot bump to a version with no checksum line"
# Captured first: grep -q closes the pipe early and pipefail would read the check's SIGPIPE as a failure.
message="$("${check}" "${work}/repo" 2>&1)"
grep -q "no line '9.9.9=<64 hex digits>'" <<< "${message}" \
    || { echo "FAIL: the message for a missing checksum does not name the version" >&2; failures=$((failures + 1)); }

fresh; rm "${work}/repo/.mvn/maven-distribution.sha256"
expect fail "no checksum file at all"

# The version the repository points at today, whatever it is: these two cases edit THAT version's line.
# They used to name 3.10.1, which made them stop testing anything the day Maven was bumped (the
# Dependabot pull request for 3.10.2 would have turned this job red because of the test itself).
current_version() {
    sed -n 's#^distributionUrl=.*/apache-maven-\([0-9][0-9A-Za-z.-]*\)-bin\.zip[[:space:]]*$#\1#p' \
        "${work}/repo/.mvn/wrapper/maven-wrapper.properties" | head -n 1
}

fresh; v="$(current_version)"
[ -n "${v}" ] || { echo "FAIL: could not read the current Maven version from the properties" >&2; failures=$((failures + 1)); }
sed -i "s/^${v//./\\.}=.*/${v}=abc123/" "${work}/repo/.mvn/maven-distribution.sha256"
expect fail "a checksum that is not 64 hex digits (the current version's)"

# The dots in a version are literal: a line for 3x10x1 must not satisfy 3.10.1.
fresh; v="$(current_version)"; wild="${v//./x}"
sed -i "s/^${v//./\\.}=/${wild}=/" "${work}/repo/.mvn/maven-distribution.sha256"
expect fail "a checksum line whose version only matches if a dot were a wildcard (${wild})"

# The same two cases when the repository points at the NEXT version, which is what a Dependabot bump
# looks like: the test must follow the version, not stay on the one it was written for.
fresh; dependabot_bump 3.10.2; v="$(current_version)"
sed -i "s/^${v//./\\.}=.*/${v}=abc123/" "${work}/repo/.mvn/maven-distribution.sha256"
expect fail "a malformed checksum when the repository points at 3.10.2"

fresh; printf 'distributionTarGzSha256Sum=%s\n' "$(printf '0%.0s' {1..64})" >> "${work}/repo/.mvn/wrapper/maven-wrapper.properties"
expect fail "a checksum key of our own back in the wrapper properties, where Dependabot deletes it"

fresh; echo "distributionSha256Sum=$(printf '0%.0s' {1..64})" >> "${work}/repo/.mvn/wrapper/maven-wrapper.properties"
expect fail "the wrapper checksum, which breaks one platform"

fresh; printf 'RUN ./mvnw -B package\n' >> "${work}/repo/app/Dockerfile"
expect fail "the Dockerfile building with the wrapper"

fresh; sed -i 's#/opt/maven/bin/mvn#mvn#g' "${work}/repo/app/Dockerfile"
expect fail "the Dockerfile not using the unpacked Maven"

fresh; sed -i 's#bash /tmp/fetch-maven.sh#bash /tmp/something-else.sh#; s#fetch-maven.sh /opt/maven#else.sh /opt/maven#' "${work}/repo/app/Dockerfile"
expect fail "the Dockerfile not fetching Maven with fetch-maven.sh"

fresh; sed -i 's/maven-distribution\.sha256/somethingElse/g' "${work}/repo/scripts/fetch-maven.sh"
expect fail "fetch-maven.sh not looking the checksum up in the file"

fresh; sed -i 's#^COPY \.mvn/maven-distribution\.sha256 .*##' "${work}/repo/app/Dockerfile"
expect fail "the Dockerfile not copying the checksum file into the fetch layer"

fresh; printf '      - run: ./mvnw -B package\n' > "${work}/repo/.github/workflows/new.yml"
expect fail "a workflow running ./mvnw"

fresh; printf '      - run: ./mvnw -B package\n' > "${work}/repo/.github/workflows/new.yml"
sed -i 's#./mvnw#mvn#' "${work}/repo/.github/workflows/new.yml"
expect pass "a workflow running mvn after fetch-maven.sh"

if [ "${failures}" -eq 0 ]; then echo "OK: check-maven-distribution.sh behaves."; fi
exit "${failures}"
