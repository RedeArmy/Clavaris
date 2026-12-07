#!/usr/bin/env bash
# Tests fetch-maven.sh with a stand-in `curl`, so they run offline and in a second: which checksum it
# looks up, that it uses an archive only if it matches, how it falls back between hosts, and what it does
# when a Maven bump arrives without its checksum line, which is what Dependabot's pull request 363 was.
# The real hosts and a real Maven are exercised by hand and by the CI jobs that call the script.
#
# Usage: ./scripts/test-fetch-maven.sh

set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
FETCH="$(pwd)/scripts/fetch-maven.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

failures=0
pass() { printf '  ok   %s\n' "$1"; }
fail() { printf '  FAIL %s\n' "$1"; failures=$((failures + 1)); }

# Two archives that look like a Maven distribution to the script: bin/mvn prints which one it is.
make_archive() { # make_archive <name> <version> <marker>
    local dir="${WORK}/build/$1/apache-maven-$2"
    mkdir -p "${dir}/bin"
    printf '#!/bin/sh\necho "Apache Maven %s [%s]"\n' "$2" "$3" > "${dir}/bin/mvn"
    chmod +x "${dir}/bin/mvn"
    tar -czf "${WORK}/$1.tar.gz" -C "${WORK}/build/$1" "apache-maven-$2"
}
sha() { sha256sum "$1" | cut -c1-64; }

# The stand-in curl: STUB_CENTRAL, STUB_GOOGLE and STUB_APACHE say what each host answers (good, bad
# or fail), and every URL asked for is logged.
mkdir -p "${WORK}/bin"
cat > "${WORK}/bin/curl" <<'STUB'
#!/usr/bin/env bash
out=""; url=""
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    --connect-timeout|--max-time) shift 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
  esac
done
echo "${url}" >> "${STUB_LOG}"
case "${url}" in
  https://repo.maven.apache.org/*) behaviour="${STUB_CENTRAL:-good}" ;;
  https://maven-central.storage-download.googleapis.com/*) behaviour="${STUB_GOOGLE:-good}" ;;
  https://archive.apache.org/*) behaviour="${STUB_APACHE:-good}" ;;
  *) behaviour=fail ;;
esac
case "${behaviour}" in
  good) cp "${STUB_GOOD}" "${out}" ;;
  bad) cp "${STUB_BAD}" "${out}" ;;
  *) exit 22 ;;
esac
STUB
chmod +x "${WORK}/bin/curl"

# run <version> [env assignments...]: Dependabot's three-line properties for <version>, the checksum
# file in CHECKSUMS_FILE (or the default one written by `checksums`), and the script run into DEST.
write_properties() {
    printf 'wrapperVersion=3.3.4\ndistributionType=only-script\ndistributionUrl=https://repo.maven.apache.org/maven2/org/apache/maven/apache-maven/%s/apache-maven-%s-bin.zip\n' "$1" "$1" > "${WORK}/maven-wrapper.properties"
}
run() { # run <version> ; env STUB_* and CHECKSUMS as set by the caller
    write_properties "$1"
    DEST="${WORK}/dest"; rm -rf "${DEST}"; : > "${WORK}/curl.log"
    OUT="${WORK}/out.log"
    PATH="${WORK}/bin:${PATH}" STUB_LOG="${WORK}/curl.log" STUB_GOOD="${WORK}/good.tar.gz" STUB_BAD="${WORK}/bad.tar.gz" \
      MAVEN_PROPERTIES="${WORK}/maven-wrapper.properties" MAVEN_CHECKSUMS="${CHECKSUMS:-${WORK}/sums}" \
      MAVEN_FETCH_ATTEMPTS=2 MAVEN_FETCH_BACKOFF_SECONDS=0 "${FETCH}" "${DEST}" > "${OUT}" 2>&1
    RC=$?
}

make_archive good 3.10.1 GOOD
make_archive bad 3.10.1 BAD
# tar and gzip put a timestamp in the archive, so rebuilding it would change its checksum: keep a copy.
cp "${WORK}/good.tar.gz" "${WORK}/good1.tar.gz"
GOOD1="$(sha "${WORK}/good1.tar.gz")"
printf '# a comment that mentions 3.10.1=%s must never be read as the line\n3.10.1=%s\n3.10.2=%s\n' "$(printf 'f%.0s' {1..64})" "${GOOD1}" "${GOOD1}" > "${WORK}/sums"

echo "an archive that matches"
run 3.10.1
[ "${RC}" -eq 0 ] && pass "is unpacked and used" || fail "exit ${RC}: $(cat "${OUT}")"
"${DEST}/bin/mvn" 2>/dev/null | grep -q "\[GOOD\]" && pass "and it is the good one" || fail "wrong archive unpacked"
[ "$(wc -l < "${WORK}/curl.log")" -eq 1 ] && grep -q "^https://repo.maven.apache.org/maven2/org/apache/maven/apache-maven/3.10.1/apache-maven-3.10.1-bin.tar.gz$" "${WORK}/curl.log" \
  && pass "from Maven Central, as the .tar.gz, in one request" || fail "unexpected requests: $(cat "${WORK}/curl.log")"

echo "a commented line is not the line"
printf '# 3.10.1=%s\n' "${GOOD1}" > "${WORK}/only-comment"
CHECKSUMS="${WORK}/only-comment" run 3.10.1
[ "${RC}" -ne 0 ] && pass "a checksum that only appears in a comment is not found" || fail "read a commented line"
[ ! -s "${WORK}/curl.log" ] && pass "and nothing was downloaded" || fail "downloaded without a checksum"

echo "the first host fails"
STUB_CENTRAL=fail run 3.10.1
[ "${RC}" -eq 0 ] && pass "the second host is used" || fail "exit ${RC}"
[ "$(wc -l < "${WORK}/curl.log")" -eq 2 ] && grep -q "googleapis" "${WORK}/curl.log" && pass "after Central, in that order" || fail "unexpected requests"

echo "the first host serves something else"
STUB_CENTRAL=bad run 3.10.1
[ "${RC}" -eq 0 ] && pass "is not trusted: the next host's archive is used" || fail "exit ${RC}"
"${DEST}/bin/mvn" 2>/dev/null | grep -q "\[GOOD\]" && pass "and what runs is the one that matched" || fail "unpacked the archive that did not match"

echo "no host serves the right archive"
STUB_CENTRAL=bad STUB_GOOGLE=bad STUB_APACHE=fail run 3.10.1
[ "${RC}" -eq 1 ] && pass "fails" || fail "exit ${RC}, expected 1"
grep -q "could not be fetched and verified" "${OUT}" && pass "and says so" || fail "no explanation"
[ ! -e "${DEST}" ] && pass "and creates nothing" || fail "unpacked an unverified archive"
[ "$(wc -l < "${WORK}/curl.log")" -eq 6 ] && pass "after trying every host in every round (2 x 3)" || fail "requests: $(wc -l < "${WORK}/curl.log")"

echo "a Dependabot bump to a version whose checksum is recorded (pull request 363)"
make_archive good2 3.10.2 GOOD2
printf '3.10.1=%s\n3.10.2=%s\n' "${GOOD1}" "$(sha "${WORK}/good2.tar.gz")" > "${WORK}/sums2"
cp "${WORK}/good2.tar.gz" "${WORK}/good.tar.gz"   # what the stand-in serves for this run
CHECKSUMS="${WORK}/sums2" run 3.10.2
[ "${RC}" -eq 0 ] && pass "the new Maven is fetched and verified from the three-line properties" || fail "exit ${RC}: $(cat "${OUT}")"
"${DEST}/bin/mvn" 2>/dev/null | grep -q "Apache Maven 3.10.2" && pass "and it is 3.10.2" || fail "wrong version"
cp "${WORK}/good1.tar.gz" "${WORK}/good.tar.gz"

echo "a Dependabot bump to a version with no checksum line"
run 3.10.3
[ "${RC}" -eq 1 ] && pass "stops" || fail "exit ${RC}, expected 1"
grep -q "No checksum recorded for Maven 3.10.3" "${OUT}" && pass "naming the version" || fail "version not named: $(cat "${OUT}")"
grep -q "3.10.3=<sha256 of apache-maven-3.10.3-bin.tar.gz>" "${OUT}" && pass "and the line to add" || fail "the line to add is not shown"
[ ! -s "${WORK}/curl.log" ] && pass "before any download" || fail "downloaded an archive it could not verify"

echo "a checksum file that is missing, or malformed"
CHECKSUMS="${WORK}/does-not-exist" run 3.10.1
[ "${RC}" -eq 1 ] && grep -q "No checksum recorded" "${OUT}" && pass "a missing file is the same as no line" || fail "missing file mishandled (exit ${RC})"
printf '3.10.1=abc123\n' > "${WORK}/short"
CHECKSUMS="${WORK}/short" run 3.10.1
[ "${RC}" -eq 1 ] && grep -q "not 64 lowercase hex digits" "${OUT}" && pass "a checksum that is not 64 hex digits is refused" || fail "malformed checksum accepted (exit ${RC})"
[ ! -s "${WORK}/curl.log" ] && pass "without downloading" || fail "downloaded with a malformed checksum"

echo "the dots of a version are literal"
printf '3x10x1=%s\n' "${GOOD1}" > "${WORK}/wild"
CHECKSUMS="${WORK}/wild" run 3.10.1
[ "${RC}" -eq 1 ] && pass "a line for 3x10x1 is not the line for 3.10.1" || fail "a dot was read as a wildcard"

echo "a checksum file saved with Windows line endings"
printf '3.10.1=%s\r\n' "${GOOD1}" > "${WORK}/crlf"
CHECKSUMS="${WORK}/crlf" run 3.10.1
[ "${RC}" -eq 0 ] && pass "still works" || fail "exit ${RC}: $(cat "${OUT}")"

echo
if [ "${failures}" -ne 0 ]; then
  echo "${failures} check(s) failed."
  exit 1
fi
echo "All fetch-maven.sh checks passed."
