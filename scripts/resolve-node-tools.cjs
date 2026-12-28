// Use the semver implementation shipped with the selected Node distribution's npm.
const fs = require("fs");
const path = require("path");
const semver = require(path.resolve(path.dirname(process.execPath), "../lib/node_modules/npm/node_modules/semver"));

function chooseVersion(metadata, nodeVersion) {
  const latest = metadata["dist-tags"].latest;
  const versions = metadata.versions;
  if (!semver.valid(latest) || !versions[latest]) throw new Error("Missing npm registry latest release");
  // A higher version may be published on a future channel before it is promoted.
  const match = Object.keys(versions)
    .filter(v => /^\d+\.\d+\.\d+$/.test(v) && semver.valid(v) && semver.lte(v, latest))
    .sort(semver.rcompare)
    .find(v => {
      const pkg = versions[v];
      return !pkg.deprecated && pkg.engines && pkg.engines.node &&
        semver.satisfies(nodeVersion, pkg.engines.node);
    });
  if (!match) throw new Error("No compatible stable release for Node " + nodeVersion);
  return match;
}

if (require.main === module) {
  const metadata = JSON.parse(fs.readFileSync(0, "utf8"));
  console.log(chooseVersion(metadata, process.versions.node));
}

module.exports = chooseVersion;
