# WALA Release Tooling

Tooling for cutting `ponder-lab/WALA` p2 update site branches. Builds a fat OSGi bundle that lets Eclipse-PDE clients (like `ponder-lab/Hybridize-Functions-Refactoring`) consume WALA via a `Require-Bundle: com.ibm.wala.ide` declaration.

## What This Is For

WALA's framework jars (`com.ibm.wala.core`, `com.ibm.wala.cast`, `com.ibm.wala.shrike`, `com.ibm.wala.util`) ship to Maven Central. The Eclipse-PDE-aware `com.ibm.wala.ide` bundle does not — and upstream `wala/WALA` does not publish a p2 update site. Eclipse-plug-in consumers therefore need a downstream-maintained p2 site whose `com.ibm.wala.ide` bundle re-exports every WALA framework class plus the Eclipse-side shell classes (`EclipseSourceFileModule`, `CorePlugin`, etc.).

`ponder-lab/WALA` carries one long-lived branch per WALA minor version (`v1.6`, `v1.7`, ...) whose `com.ibm.wala-repository/` directory holds the pre-built p2 artifacts. `build-fat-bundle.sh` produces that directory's contents from upstream WALA and a previous-version fat bundle's shell classes.

## When To Use It

When an Ariadne (`wala/ML`) release advances its WALA dependency to a new minor (e.g., 0.42.0 -> 0.43.0 bumped WALA `1.6.12` -> `1.7.1`), Eclipse-plug-in consumers will fail at runtime with `AbstractMethodError` against the old `v<N-1>` p2 site. Cut a new `v<N>` branch on `ponder-lab/WALA` carrying a matching fat bundle.

The wiki captures the surrounding release procedure: <https://github.com/ponder-lab/WALA/wiki/Cut-a-new-release>.

## Prerequisites

- An Eclipse install with the p2 publisher (`ECLIPSE_HOME` pointing at it).
- A previous-version fat bundle to extract the Eclipse-side shell classes from. By default the script picks the newest `com.ibm.wala.ide-1.6.*` in `~/.m2/repository/p2/osgi/bundle/com.ibm.wala.ide`; pass an explicit path as the second arg if needed.
- `java`, `jar`, `python3`, `curl`, `unzip` on the path.

## Usage

```sh
export ECLIPSE_HOME=/path/to/eclipse
./build-fat-bundle.sh 1.7.1
```

Output lands in `./out/com.ibm.wala-repository/`. The script prints the suggested `git checkout`/`rsync`/`commit`/`push` sequence to commit the artifacts onto a fresh `v<major>.<minor>` branch on `ponder-lab/WALA`.

## What the Script Does

1. Pulls `com.ibm.wala.{cast,core,shrike,util}-<version>.jar` from Maven Central (or `~/.m2` if cached).
2. Reads `com.ibm.wala.cast-<version>.pom` to detect Guava's version, then pulls `guava-<gv>-jre.jar` and `failureaccess-1.0.3.jar`. Guava became a runtime dep of `cast` starting in WALA 1.7.
3. Extracts `com/ibm/wala/ide/**` shell classes from the previous-version fat bundle. These are stable across minor WALA bumps; if a future WALA changes them, the script will need to learn to build them from the WALA source repo.
4. Generates `META-INF/MANIFEST.MF` with `Bundle-Version: <wala-version>.<timestamp>`, `Bundle-ClassPath` listing every nested jar, and `Export-Package` enumerated from the actual classes (every WALA package plus `com.google.common.*`).
5. Packages `com.ibm.wala.ide_<version>.<timestamp>.jar` and a companion `com.ibm.wala.ide_feature_<version>.<timestamp>.jar`.
6. Runs Eclipse's `org.eclipse.equinox.p2.publisher.FeaturesAndBundlesPublisher` to generate `content.jar` and `artifacts.jar`.

## Why Fat Bundle Instead of Maven Central Resolution

Ariadne's shaded JAR strips WALA from its output (see `com.ibm.wala.cast.python.ml/pom.xml`'s `maven-shade-plugin` excludes). Clients are expected to provide WALA from a separate source. That source has historically been the `ponder-lab/WALA` p2 site; this repo automates producing it.

Switching to per-module Maven-Central WALA resolution would require Ariadne to stop stripping WALA from its shaded JAR (or publish each module separately), and would require Hybridize to refactor its `Require-Bundle: com.ibm.wala.ide` into individual `Import-Package` declarations. That migration is tracked separately and is independent of this tooling.

## License

Same as `ponder-lab/WALA` (Eclipse Public License 2.0 / WALA license).
