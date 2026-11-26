#!/bin/bash
#
# Downloads the current Xentara Debian ("bookworm") packages this repo needs and converts them to RPMs,
# using the same download-verify-convert logic as embedded ocean's own RPM-distro installer (the
# repository metadata fetch/GPG verification and the alien-in-a-container conversion step are the same;
# see https://github.com/lucamaf/xentara-tutorial's xentara-installer-rpm.sh for the original), but for
# a fixed package list and with no interactive skill picker, and it stops after producing the .rpm files
# instead of running 'dnf install' - this host runs RHEL in image mode (bootc), so Xentara is installed by
# COPYing RPMs into images/ipc1/Containerfile.base, not by an installer running live on the host.
#
# This script never touches the host beyond downloading files and running a container, so it's safe to
# run anywhere with podman/docker (IPC3, a laptop, CI) rather than on IPC1 itself. It leaves the converted
# .rpm files in ./output/ instead of deleting them, so they can be copied into images/ipc1/ and picked up
# by Containerfile.base's 'COPY xentara-*.rpm' step.
#
# Usage: ./fetch-and-convert.sh [package...]
#   Defaults to: xentara xentara-modbus-driver xentara-mqtt-client xentara-cpp-control
#   (the packages images/ipc1/Containerfile.base and ContainerfileXentara currently install)

set -e
set -o pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
output_dir="${script_dir}/output"

packages=("$@")
if (( ${#packages[@]} == 0 )) ; then
	packages=(xentara xentara-modbus-driver xentara-mqtt-client xentara-cpp-control)
fi

main_repo_url=https://download.xentara.io/apt/
suite=debian-bookworm/stable
repo_components=(non-free misc)

case "$(uname -m)" in
	x86_64 ) deb_arch=amd64 ;;
	aarch64 ) deb_arch=arm64 ;;
	armv7l ) deb_arch=armhf ;;
	* ) echo "ERROR: unsupported architecture $(uname -m)" > /dev/stderr ; exit 1 ;;
esac

work_dir=$(mktemp -d)
convert_dir="${work_dir}/convert"
mkdir -p "${convert_dir}"
cleanup() { rm -rf "${work_dir}"; }
trap cleanup EXIT

download_file() {
	local url="$1" destination="$2"
	wget --quiet --no-netrc --output-document="${destination}" "${url}"
}

# Debian system libraries Xentara packages may depend on - purely informational here (see deb_to_rpm_map
# in xentara-installer-rpm.sh for the authoritative mapping used when actually installing on the host).
declare -A deb_to_rpm_map=(
	['libc6']='glibc' ['libstdc++6']='libstdc++' ['libgcc-s1']='libgcc' ['libatomic1']='libatomic'
	['libssl3']='openssl-libs' ['zlib1g']='zlib' ['libzstd1']='libzstd' ['liblzma5']='xz-libs'
	['libbz2-1.0']='bzip2-libs' ['libcap2']='libcap' ['libsystemd0']='systemd-libs' ['libudev1']='systemd-libs'
	['libyaml-0-2']='libyaml' ['libpcre2-8-0']='pcre2' ['ca-certificates']='ca-certificates' ['systemd']='systemd'
)

parse_deb_depends() {
	local depends="$1"
	local -a items
	IFS=',' read -ra items <<< "${depends}"
	local item
	for item in "${items[@]}" ; do
		item="${item%%|*}"
		item="${item%%(*}"
		item="${item%%:*}"
		item="${item//[[:space:]]/}"
		[[ -n ${item} ]] && echo "${item}"
	done
}

#########################################
# Download and verify the repo metadata
#########################################

echo "Fetching the embedded ocean signing key..."
keyring_path="${work_dir}/xentara-archive-keyring.gpg"
download_file "https://download.xentara.io/apt/support-files/xentara-archive-keyring.gpg" "${keyring_path}"

export GNUPGHOME="${work_dir}/gnupg"
mkdir -m 700 "${GNUPGHOME}"

dists_url="${main_repo_url}dists/${suite}"
release_file="${work_dir}/Release"

echo "Downloading and verifying ${dists_url}/InRelease ..."
download_file "${dists_url}/InRelease" "${work_dir}/InRelease"
gpgv --quiet --keyring "${keyring_path}" --output "${release_file}" "${work_dir}/InRelease"

get_release_hash() {
	local path="$1"
	awk -v path="${path}" '/^SHA256:/ { in_block = 1; next } /^[^ ]/ { in_block = 0 } in_block && $3 == path { print $1; exit }' "${release_file}"
}

declare -A pkg_versions pkg_depends pkg_urls pkg_sha256s provided_by

for component in "${repo_components[@]}" ; do
	list_path=""
	for ext in xz gz '' ; do
		candidate="${component}/binary-${deb_arch}/Packages${ext:+.}${ext}"
		hash=$(get_release_hash "${candidate}")
		if [[ -n ${hash} ]] ; then
			list_path="${candidate}"
			list_ext="${ext}"
			list_hash="${hash}"
			break
		fi
	done
	if [[ -z ${list_path} ]] ; then
		continue
	fi

	list_file="${work_dir}/Packages_${component}.${list_ext:-plain}"
	echo "Downloading ${dists_url}/${list_path} ..."
	download_file "${dists_url}/${list_path}" "${list_file}"
	if [[ $(sha256sum "${list_file}" | cut -d ' ' -f 1) != "${list_hash}" ]] ; then
		echo "ERROR: ${list_path} does not match its signed checksum" > /dev/stderr
		exit 1
	fi

	package="" version="" depends="" filename="" sha256="" provides=""
	register() {
		if [[ -n ${provides} ]] ; then
			local virtual
			while read -r virtual ; do
				[[ -n ${virtual} && ${virtual} != "${package}" ]] && provided_by[${virtual}]="${package}"
			done < <(parse_deb_depends "${provides}")
		fi

		if [[ -z ${package} || -z ${version} || -z ${filename} || -z ${sha256} ]] ; then
			return
		fi
		local existing="${pkg_versions[${package}]}"
		if [[ -n ${existing} ]] && ! { [[ "$(printf '%s\n%s\n' "${existing}" "${version}" | sort -V | tail -n 1)" == "${version}" ]] ; } ; then
			return
		fi
		pkg_versions[${package}]="${version}"
		pkg_depends[${package}]="${depends}"
		pkg_urls[${package}]="${main_repo_url}${filename}"
		pkg_sha256s[${package}]="${sha256}"
	}

	while IFS= read -r line ; do
		if [[ -z ${line} ]] ; then
			register
			package="" version="" depends="" filename="" sha256="" provides=""
			continue
		fi
		case "${line}" in
			Package:* ) package="${line#Package: }" ;;
			Version:* ) version="${line#Version: }" ;;
			Depends:* ) depends+="${depends:+, }${line#Depends: }" ;;
			Pre-Depends:* ) depends+="${depends:+, }${line#Pre-Depends: }" ;;
			Provides:* ) provides="${line#Provides: }" ;;
			Filename:* ) filename="${line#Filename: }" ;;
			SHA256:* ) sha256="${line#SHA256: }" ;;
		esac
	done < <(
		case "${list_ext}" in
			xz ) xz --decompress --stdout "${list_file}" ;;
			gz ) gzip --decompress --stdout "${list_file}" ;;
			* ) cat "${list_file}" ;;
		esac
	)
	register
done

if (( ${#pkg_versions[@]} == 0 )) ; then
	echo "ERROR: no packages found for ${suite}" > /dev/stderr
	exit 1
fi

#########################################
# Resolve the requested packages against Xentara's own dependencies
#########################################

declare -a resolved=()
declare -A seen=()
declare -a dropped_system_depends=()
queue=("${packages[@]}")
while (( ${#queue[@]} )) ; do
	pkg="${queue[0]}"
	queue=("${queue[@]:1}")
	[[ -n ${seen[${pkg}]} ]] && continue
	seen[${pkg}]=1

	if [[ -z ${pkg_versions[${pkg}]} ]] ; then
		echo "ERROR: package '${pkg}' not found in ${suite}" > /dev/stderr
		exit 1
	fi
	resolved+=("${pkg}")

	while read -r dep ; do
		[[ -z ${dep} ]] && continue
		if [[ -n ${pkg_versions[${dep}]} ]] ; then
			queue+=("${dep}")
		elif [[ -n ${provided_by[${dep}]} ]] ; then
			# a virtual package (e.g. a shared library another Xentara package Provides) - queue the
			# real package that provides it instead of flagging it as a missing system dependency
			queue+=("${provided_by[${dep}]}")
		elif [[ -z ${deb_to_rpm_map[${dep}]} ]] ; then
			dropped_system_depends+=("${dep} (needed by ${pkg})")
		fi
	done < <(parse_deb_depends "${pkg_depends[${pkg}]}")
done

echo
echo "Packages to convert (with their Xentara-internal dependencies):"
for pkg in "${resolved[@]}" ; do
	echo "  - ${pkg} ${pkg_versions[${pkg}]}"
done
if (( ${#dropped_system_depends[@]} )) ; then
	echo
	echo "NOTE: these Debian dependencies have no RPM mapping in this script and are not handled here -" \
	     "check images/ipc1/Containerfile.base installs them (or their RHEL equivalent) separately:"
	printf '  - %s\n' "${dropped_system_depends[@]}" | sort -u
fi

#########################################
# Download the .deb files
#########################################

echo
for pkg in "${resolved[@]}" ; do
	pkg_dir="${convert_dir}/${pkg}"
	mkdir -p "${pkg_dir}"
	deb_file="${pkg_dir}/${pkg}.deb"
	echo "Downloading ${pkg} ${pkg_versions[${pkg}]} ..."
	download_file "${pkg_urls[${pkg}]}" "${deb_file}"
	if [[ $(sha256sum "${deb_file}" | cut -d ' ' -f 1) != "${pkg_sha256s[${pkg}]}" ]] ; then
		echo "ERROR: ${pkg} did not match its signed checksum" > /dev/stderr
		exit 1
	fi
done

#########################################
# Convert in a container (podman preferred, docker as a fallback)
#########################################

container_engine=podman
command -v podman > /dev/null || container_engine=docker

conversion_image=localhost/xentara-deb2rpm:bookworm
conversion_base_image=docker.io/library/debian:bookworm

if ! "${container_engine}" image inspect "${conversion_image}" > /dev/null 2>&1 ; then
	echo
	echo "Building the conversion image (${conversion_base_image} + alien)..."
	image_dir="${work_dir}/image"
	mkdir -p "${image_dir}"
	cat > "${image_dir}/Containerfile" <<CONTAINERFILE
FROM ${conversion_base_image}
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install --yes --no-install-recommends alien fakeroot rpm dpkg-dev && rm -rf /var/lib/apt/lists/*
CONTAINERFILE
	"${container_engine}" build --tag "${conversion_image}" "${image_dir}"
fi

cat > "${convert_dir}/convert.sh" <<'CONVERT_SCRIPT'
#!/bin/bash
for dir in /work/*/ ; do
	pkg_dir="${dir%/}"
	deb_file=$(ls "${pkg_dir}"/*.deb 2> /dev/null | head -n 1)
	[[ -z ${deb_file} ]] && continue

	options=(--to-rpm --keep-version)
	rm -rf "${pkg_dir}/control"
	if dpkg-deb --control "${deb_file}" "${pkg_dir}/control" 2> /dev/null ; then
		scripts_ok=true
		for script in preinst postinst prerm postrm ; do
			if [[ -f ${pkg_dir}/control/${script} ]] && grep -Eq 'deb-systemd|invoke-rc\.d|update-rc\.d|dpkg-maintscript-helper|dpkg-divert|dpkg-statoverride|debconf|db_[a-z]+|adduser|addgroup' "${pkg_dir}/control/${script}" ; then
				scripts_ok=false
			fi
		done
		if ${scripts_ok} ; then
			options+=(--scripts)
		else
			touch "${pkg_dir}/scripts_dropped"
		fi
	fi

	( cd "${pkg_dir}" && fakeroot alien "${options[@]}" "${deb_file}" > alien.log 2>&1 ) || touch "${pkg_dir}/failed"
done
CONVERT_SCRIPT

echo
echo "Converting packages to RPM in a container..."
"${container_engine}" run --rm --volume "${convert_dir}:/work:Z" "${conversion_image}" bash /work/convert.sh

if [[ ${container_engine} == docker ]] ; then
	sudo chown -R "$(id -u):$(id -g)" "${convert_dir}"
fi

#########################################
# Collect the results
#########################################

mkdir -p "${output_dir}"
echo
echo "Results:"
failed=0
for pkg in "${resolved[@]}" ; do
	pkg_dir="${convert_dir}/${pkg}"
	if [[ -e ${pkg_dir}/failed ]] ; then
		echo "  FAILED: ${pkg} - see below"
		cat "${pkg_dir}/alien.log" > /dev/stderr
		failed=1
		continue
	fi

	rpm_file=$(ls "${pkg_dir}"/*.rpm 2> /dev/null | head -n 1)
	if [[ -z ${rpm_file} ]] ; then
		echo "  FAILED: ${pkg} - no RPM produced"
		failed=1
		continue
	fi

	cp "${rpm_file}" "${output_dir}/"
	note=""
	[[ -e ${pkg_dir}/scripts_dropped ]] && note=" (maintainer scripts dropped - see README)"
	echo "  $(basename "${rpm_file}")${note}"
done

if (( failed )) ; then
	echo
	echo "ERROR: one or more packages failed to convert." > /dev/stderr
	exit 1
fi

echo
echo "RPMs written to ${output_dir}/"
echo "Review them, then copy the ones you want into images/ipc1/ to replace the existing xentara-*.rpm files."
