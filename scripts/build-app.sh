#!/bin/sh
set -eu

if [ "$#" -ne 0 ]; then
    echo "Usage: $0" >&2
    exit 2
fi

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
project_dir=$(dirname -- "$script_dir")
dist_dir="$project_dir/dist"
app_bundle="$dist_dir/Appgarden.app"
staging_bundle="$dist_dir/.Appgarden.app.staging"
contents_dir="$staging_bundle/Contents"
resources_dir="$contents_dir/Resources"
resource_bundle_name="Appgarden_Appgarden.bundle"

cd "$project_dir"
swift build -c release --product Appgarden
bin_dir=$(swift build -c release --show-bin-path)
executable="$bin_dir/Appgarden"
resource_bundle="$bin_dir/$resource_bundle_name"

if [ ! -x "$executable" ]; then
    echo "Missing release executable: $executable" >&2
    exit 1
fi
if [ ! -d "$resource_bundle" ]; then
    echo "Missing SwiftPM resource bundle: $resource_bundle" >&2
    exit 1
fi

mkdir -p "$dist_dir"
rm -rf "$staging_bundle"
trap 'rm -rf "$staging_bundle"' EXIT HUP INT TERM
mkdir -p "$contents_dir/MacOS" "$resources_dir"

/usr/bin/ditto "$executable" "$contents_dir/MacOS/Appgarden"
/usr/bin/ditto "$resource_bundle" "$resources_dir/$resource_bundle_name"
/usr/bin/ditto "$script_dir/Appgarden-Info.plist" "$contents_dir/Info.plist"

# SwiftPM's generated Bundle.module accessor checks this bundle-root location.
# Keep the actual resource in the conventional Contents/Resources directory.
ln -s "Contents/Resources/$resource_bundle_name" "$staging_bundle/$resource_bundle_name"

/usr/bin/plutil -lint "$contents_dir/Info.plist"

rm -rf "$app_bundle"
mv "$staging_bundle" "$app_bundle"
trap - EXIT HUP INT TERM

echo "Built $app_bundle"
