set -eu
umask 077
d=$(mktemp -d "${TMPDIR:-/tmp}/orca-merge-test.XXXXXXXX")
echo "$d"
python3 tests/merge/make.py "$d"
swiftc -swift-version 5 src/Anchor.swift src/Views.swift src/Progress.swift src/Merge.swift tests/merge/main.swift -o "$d/check"
"$d/check" "$d"
