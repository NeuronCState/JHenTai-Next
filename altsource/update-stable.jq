def semver: split("-")[0] | split(".") | map(tonumber);

def prerelease_asset:
  (.downloadURL // "")
  | test("/releases/download/v?[0-9]+\\.[0-9]+\\.[0-9]+-[0-9A-Za-z.-]+(\\+[0-9A-Za-z.-]+)?/");

.apps[0].versions[0] as $current |
[($version | semver), ($build | tonumber)] as $candidate |
[($current.version | semver), ($current.buildVersion | tonumber)] as $published |
if $candidate > $published or ($candidate == $published and ($current | prerelease_asset)) then
  .apps[0].versions[0] = {
    version: $version, buildVersion: $build, date: $release[0].publishedAt,
    localizedDescription: $release[0].body, downloadURL: $url, size: $size
  }
else . end
