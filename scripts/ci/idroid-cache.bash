#!/usr/bin/env bash
# Cache only the prepared guest. iDroid stores guest modes and owners in
# user.* extended attributes, which actions/cache's default tar loses.
set -euo pipefail

cache=${IDROID_CACHE:?}
work=${IDROID_WORK:?}
xcode=root/Applications/Xcode.app
ikernel=build-ikernel/ikernel

case "${1:?expected pack or restore}" in
    pack)
        cd "$work"
        mkdir -p "$cache/scripts"
        cp "$(dirname "$XCODE_RUNNER")"/{run-xcodebuild-linux.sh,prepare-swiftpm-offline.py,fetch-toolchain.sh,unmount-workspace.sh} "$cache/scripts/"

        # Leave room in the default 10 GiB quota for DerivedData. If the full
        # guest won't fit, keep the expensive firmware install and ikernel.
        budget=$((9 * 1024 * 1024 * 1024))
        tar --xattrs --exclude="$xcode" --exclude=root/work/workspace -cf - root "$ikernel" |
            zstd -T0 -6 --long=30 -o "$cache/guest.tar.zst"
        guest_size=$(wc -c < "$cache/guest.tar.zst")
        if (( guest_size > budget )); then
            echo "::warning::iDroid alone exceeds the cache budget ($guest_size bytes)"
            exit 1
        fi
        tar --xattrs -cf - "$xcode" | zstd -T0 -6 --long=30 -o xcode.tar.zst
        xcode_size=$(wc -c < xcode.tar.zst)
        echo "Compressed guest: $guest_size bytes, Xcode: $xcode_size bytes"
        if (( guest_size + xcode_size <= budget )); then
            mv xcode.tar.zst "$cache/"
        else
            echo "::notice::Caching iDroid without Xcode to stay within the cache budget"
        fi
        ;;
    restore)
        test -x "$cache/scripts/run-xcodebuild-linux.sh"
        test -f "$cache/scripts/prepare-swiftpm-offline.py"
        test -f "$cache/scripts/unmount-workspace.sh"
        # Publish only a working guest. A failed restore leaves the action's
        # work directory untouched for a clean install.
        staging=$(mktemp -d "$work.XXXXXXXX")
        cd "$staging"
        zstd -dc --long=30 "$cache/guest.tar.zst" | tar --xattrs -xpf -
        "$ikernel" --root "$staging/root" --panel-port 0 /usr/bin/sw_vers
        if [[ -f "$cache/xcode.tar.zst" ]]; then
            zstd -dc --long=30 "$cache/xcode.tar.zst" | tar --xattrs -xpf -
            "$ikernel" --root "$staging/root" --panel-port 0 /bin/sh -ec \
                'export HOME=/var/root DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
                 "$DEVELOPER_DIR/usr/bin/xcodebuild" -version'
        else
            TOOLCHAIN_REPO=owngoal-dev/xcodebuild-linux-action-arm64 \
                "$cache/scripts/fetch-toolchain.sh" "$staging/root" "$staging/$ikernel"
        fi
        mv "$staging" "$work"
        ;;
    *) exit 2 ;;
esac
