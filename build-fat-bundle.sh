#!/usr/bin/env bash
# Build a ponder-lab/WALA fat-bundle p2 update site for a given upstream WALA
# version. Output is a com.ibm.wala-repository/ directory ready to commit on a
# v<major>.<minor> branch of ponder-lab/WALA.
#
# See README.md for the broader context (why a fat bundle, what's inside, the
# end-to-end release procedure).
set -euo pipefail

usage() {
	cat <<EOF >&2
Usage: $0 <wala-version> [<ide-classes-source-jar>]

  <wala-version>            Upstream WALA release, e.g. 1.7.1.
  <ide-classes-source-jar>  Existing p2 fat-bundle jar to extract the
                            com.ibm.wala.ide.* shell classes from. Defaults
                            to ~/.m2/repository/p2/osgi/bundle/com.ibm.wala.ide
                            's most recent 1.6.x entry (you must have built
                            Hybridize at least once for that to be populated).

Environment:
  ECLIPSE_HOME              Path to an Eclipse install containing
                            org.eclipse.equinox.launcher_*.jar. Required —
                            the p2 publisher is launched from there.
  OUT_DIR                   Destination directory. Defaults to ./out.
  TIMESTAMP                 Override the YYYYMMDDHHMM timestamp suffix on the
                            bundle's Bundle-Version. Defaults to UTC now.

Output:
  \$OUT_DIR/com.ibm.wala-repository/
    plugins/com.ibm.wala.ide_<wala-version>.<timestamp>.jar
    features/com.ibm.wala.ide_feature_<wala-version>.<timestamp>.jar
    content.jar, artifacts.jar, category.xml, site.xml
EOF
	exit 1
}

[ $# -lt 1 ] && usage
WALA_VERSION="$1"
IDE_SOURCE="${2:-}"
TIMESTAMP="${TIMESTAMP:-$(date -u +%Y%m%d%H%M)}"
BUNDLE_VERSION="${WALA_VERSION}.${TIMESTAMP}"
OUT_DIR="${OUT_DIR:-$(pwd)/out}"
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

: "${ECLIPSE_HOME:?ECLIPSE_HOME must point to an Eclipse install (contains plugins/org.eclipse.equinox.launcher_*.jar)}"

ECLIPSE_LAUNCHER=$(find "$ECLIPSE_HOME/plugins" -name "org.eclipse.equinox.launcher_*.jar" 2>/dev/null | sort | tail -1)
[ -z "$ECLIPSE_LAUNCHER" ] && {
	echo "ERROR: no equinox launcher jar under $ECLIPSE_HOME/plugins" >&2
	exit 2
}

CENTRAL="https://repo1.maven.org/maven2"
M2_REPO="${HOME}/.m2/repository"

# --- Fetch WALA jars from Maven Central -------------------------------------
echo "[1/6] Fetching WALA $WALA_VERSION framework jars"
ASSEMBLY="$WORK_DIR/assembly"
mkdir -p "$ASSEMBLY/lib" "$ASSEMBLY/META-INF" "$ASSEMBLY/com/ibm/wala"

for module in cast core shrike util; do
	jar="com.ibm.wala.${module}-${WALA_VERSION}.jar"
	dest="$ASSEMBLY/lib/$jar"
	url="$CENTRAL/com/ibm/wala/com.ibm.wala.${module}/${WALA_VERSION}/$jar"
	if [ -f "$M2_REPO/com/ibm/wala/com.ibm.wala.${module}/${WALA_VERSION}/$jar" ]; then
		cp "$M2_REPO/com/ibm/wala/com.ibm.wala.${module}/${WALA_VERSION}/$jar" "$dest"
	else
		curl -fsSL -o "$dest" "$url"
	fi
done

# --- Detect Guava version from WALA's cast pom ------------------------------
echo "[2/6] Detecting Guava version from WALA cast pom"
CAST_POM="$WORK_DIR/cast.pom"
if [ -f "$M2_REPO/com/ibm/wala/com.ibm.wala.cast/${WALA_VERSION}/com.ibm.wala.cast-${WALA_VERSION}.pom" ]; then
	cp "$M2_REPO/com/ibm/wala/com.ibm.wala.cast/${WALA_VERSION}/com.ibm.wala.cast-${WALA_VERSION}.pom" "$CAST_POM"
else
	curl -fsSL -o "$CAST_POM" \
		"$CENTRAL/com/ibm/wala/com.ibm.wala.cast/${WALA_VERSION}/com.ibm.wala.cast-${WALA_VERSION}.pom"
fi

GUAVA_VERSION="$(python3 - "$CAST_POM" <<'PY'
import sys, re
content = open(sys.argv[1]).read()
m = re.search(r'<artifactId>guava</artifactId>\s*<version>([^<]+)</version>', content, re.DOTALL) or \
    re.search(r'<groupId>com\.google\.guava</groupId>\s*<artifactId>guava</artifactId>\s*<version>([^<]+)</version>', content, re.DOTALL)
print(m.group(1) if m else "")
PY
)"
[ -z "$GUAVA_VERSION" ] && { echo "ERROR: no Guava dep in WALA cast pom" >&2; exit 3; }
echo "       Guava $GUAVA_VERSION"

# failureaccess transitive dep — pin to 1.0.3 (Guava 33.5 default; safe for 32-34)
FAILUREACCESS_VERSION="1.0.3"

for spec in "guava:guava:${GUAVA_VERSION}-jre" "guava:failureaccess:${FAILUREACCESS_VERSION}"; do
	IFS=":" read -r group artifact ver <<<"$spec"
	jar="${artifact}-${ver}.jar"
	dest="$ASSEMBLY/lib/$jar"
	url="$CENTRAL/com/google/${group}/${artifact}/${ver}/$jar"
	cached="$M2_REPO/com/google/${group}/${artifact}/${ver}/$jar"
	if [ -f "$cached" ]; then
		cp "$cached" "$dest"
	else
		curl -fsSL -o "$dest" "$url"
	fi
done

# --- Extract com.ibm.wala.ide.* shell classes -------------------------------
echo "[3/6] Extracting com.ibm.wala.ide.* shell classes"
if [ -z "$IDE_SOURCE" ]; then
	IDE_SOURCE=$(find "$M2_REPO/p2/osgi/bundle/com.ibm.wala.ide" -name "com.ibm.wala.ide-1.6.*.jar" 2>/dev/null | sort | tail -1)
	[ -z "$IDE_SOURCE" ] && { echo "ERROR: no fallback fat bundle found; pass <ide-classes-source-jar> explicitly" >&2; exit 4; }
	echo "       (default) $IDE_SOURCE"
fi
(cd "$ASSEMBLY" && unzip -q -o "$IDE_SOURCE" 'com/ibm/wala/ide/*' plugin.properties 2>/dev/null || true)

# --- Generate MANIFEST.MF ---------------------------------------------------
echo "[4/6] Generating MANIFEST.MF"
python3 - "$ASSEMBLY" "$BUNDLE_VERSION" "$WALA_VERSION" "$GUAVA_VERSION" "$FAILUREACCESS_VERSION" <<'PY'
import sys, os, zipfile, pathlib

assembly, bundle_version, wala_v, guava_v, fa_v = sys.argv[1:]
lib_dir = pathlib.Path(assembly) / "lib"
lib_jars = [
	f"com.ibm.wala.cast-{wala_v}.jar",
	f"com.ibm.wala.core-{wala_v}.jar",
	f"com.ibm.wala.shrike-{wala_v}.jar",
	f"com.ibm.wala.util-{wala_v}.jar",
	f"guava-{guava_v}-jre.jar",
	f"failureaccess-{fa_v}.jar",
]
bundle_classpath = "." + "".join("," + f"lib/{j}" for j in lib_jars)

# Enumerate packages from the WALA + Guava jars (skip META-INF, multi-release shadows)
packages = set()
for jar in lib_jars:
	with zipfile.ZipFile(lib_dir / jar) as z:
		for name in z.namelist():
			if not name.endswith(".class"):
				continue
			if name.startswith("META-INF/") or "/META-INF/" in name:
				continue
			pkg = "/".join(name.split("/")[:-1])
			if pkg:
				packages.add(pkg.replace("/", "."))

# Add the com.ibm.wala.ide.* packages from the bundle root (extracted earlier)
ide_root = pathlib.Path(assembly) / "com" / "ibm" / "wala" / "ide"
if ide_root.exists():
	for sub in ide_root.rglob("*.class"):
		rel = sub.relative_to(pathlib.Path(assembly)).parent
		packages.add(str(rel).replace("/", "."))

export_pkgs = ",".join(sorted(packages))

require_bundle = (
	"org.eclipse.pde.core,org.eclipse.jface,org.eclipse.ui,"
	"org.eclipse.core.resources,org.eclipse.core.runtime,org.eclipse.jdt.core,"
	"org.eclipse.ui.ide,org.eclipse.jdt,org.eclipse.jdt.launching,"
	'org.eclipse.e4.ui.workbench;bundle-version="1.2.2";resolution:=optional'
)

entries = [
	("Manifest-Version", "1.0"),
	("Bundle-ManifestVersion", "2"),
	("Eclipse-LazyStart", "true"),
	("Bundle-Name", "%pluginName"),
	("Bundle-SymbolicName", "com.ibm.wala.ide"),
	("Bundle-Version", bundle_version),
	("Bundle-Vendor", "%providerName"),
	("Bundle-Localization", "plugin"),
	("Require-Bundle", require_bundle),
	("Bundle-ActivationPolicy", "lazy"),
	("Bundle-RequiredExecutionEnvironment", "JavaSE-17"),
	("Automatic-Module-Name", "com.ibm.wala.ide"),
	("Bundle-ClassPath", bundle_classpath),
	("Export-Package", export_pkgs),
]

# OSGi manifest line-wrap: first line ≤72 bytes, continuation lines lead with
# a space and have ≤71 bytes of body each.
def emit(key, value):
	line = f"{key}: {value}".encode("utf-8")
	if len(line) <= 72:
		return [line.decode("utf-8")]
	out = [line[:72].decode("utf-8")]
	rest = line[72:]
	while len(rest) > 71:
		out.append(" " + rest[:71].decode("utf-8"))
		rest = rest[71:]
	if rest:
		out.append(" " + rest.decode("utf-8"))
	return out

with open(os.path.join(assembly, "META-INF", "MANIFEST.MF"), "w") as f:
	for k, v in entries:
		for line in emit(k, v):
			f.write(line + "\r\n")
	f.write("\r\n")
PY

# --- Package the bundle jar -------------------------------------------------
echo "[5/6] Packaging com.ibm.wala.ide_${BUNDLE_VERSION}.jar"
BUNDLE_JAR="$WORK_DIR/com.ibm.wala.ide_${BUNDLE_VERSION}.jar"
(cd "$ASSEMBLY" && jar cfm "$BUNDLE_JAR" META-INF/MANIFEST.MF lib com plugin.properties)

# --- Build the feature jar --------------------------------------------------
FEATURE_DIR="$WORK_DIR/feature"
mkdir -p "$FEATURE_DIR"
cat >"$FEATURE_DIR/feature.xml" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<feature
      id="com.ibm.wala.ide_feature"
      label="%featureName"
      version="${BUNDLE_VERSION}"
      provider-name="%providerName">

   <plugin
         id="com.ibm.wala.ide"
         download-size="0"
         install-size="0"
         version="${BUNDLE_VERSION}"
         unpack="false"/>

</feature>
EOF
cat >"$FEATURE_DIR/feature.properties" <<EOF
featureName=WALA Eclipse IDE Plug-in
providerName=ponder-lab (forked from IBM)
EOF
FEATURE_JAR="$WORK_DIR/com.ibm.wala.ide_feature_${BUNDLE_VERSION}.jar"
(cd "$FEATURE_DIR" && jar cf "$FEATURE_JAR" feature.xml feature.properties)

# --- Run p2 publisher -------------------------------------------------------
echo "[6/6] Running Eclipse p2 publisher"
mkdir -p "$OUT_DIR/com.ibm.wala-repository/plugins" "$OUT_DIR/com.ibm.wala-repository/features"
cp "$BUNDLE_JAR" "$OUT_DIR/com.ibm.wala-repository/plugins/"
cp "$FEATURE_JAR" "$OUT_DIR/com.ibm.wala-repository/features/"

cat >"$OUT_DIR/com.ibm.wala-repository/category.xml" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<site>
    <feature id="com.ibm.wala.ide_feature">
        <category name="main"/>
    </feature>
   <category-def name="main" label="Wala"/>
</site>
EOF
cat >"$OUT_DIR/com.ibm.wala-repository/site.xml" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<site>
    <feature url="features/com.ibm.wala.ide_feature_${BUNDLE_VERSION}.jar"
             id="com.ibm.wala.ide_feature"
             version="${BUNDLE_VERSION}"/>
</site>
EOF

rm -f "$OUT_DIR/com.ibm.wala-repository/content.jar" \
      "$OUT_DIR/com.ibm.wala-repository/artifacts.jar"

java -jar "$ECLIPSE_LAUNCHER" \
	-application org.eclipse.equinox.p2.publisher.FeaturesAndBundlesPublisher \
	-metadataRepository "file://$OUT_DIR/com.ibm.wala-repository" \
	-artifactRepository "file://$OUT_DIR/com.ibm.wala-repository" \
	-source "$OUT_DIR/com.ibm.wala-repository" \
	-metadataRepositoryName "WALA ${WALA_VERSION}" \
	-artifactRepositoryName "WALA ${WALA_VERSION}" \
	-publishArtifacts -compress 2>&1 | tail -5

echo
echo "Done. Output: $OUT_DIR/com.ibm.wala-repository/"
echo
echo "Next steps (see README.md for the commit/push procedure):"
echo "  cd \$WALA_CHECKOUT"
echo "  git checkout -b v${WALA_VERSION%.*} <upstream-tag>"
echo "  rsync -a $OUT_DIR/com.ibm.wala-repository/ com.ibm.wala-repository/"
echo "  git add -f com.ibm.wala-repository/{artifacts.jar,content.jar,site.xml,features,plugins}"
echo "  git commit -m 'Pre-built p2 update site for WALA ${WALA_VERSION}'"
echo "  git push -u origin v${WALA_VERSION%.*}"
