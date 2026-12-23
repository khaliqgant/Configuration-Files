# Homebrew packages for macOS. See install/README.md.
#
# The package lists are split by machine profile:
#   Brewfile.base         shared CLI and developer tools (every Mac)
#   Brewfile.worker       headless agent Mac minis
#   Brewfile.coordinator  the interactive desktop Mac
#
# This file keeps the old behavior: `brew bundle --file=Brewfile` (or `brew bundle`
# from the repository root) installs the coordinator profile, base + coordinator.
# Prefer `bash install/apps.sh --profile=worker|coordinator`.
dir = File.dirname(File.expand_path(__FILE__))
%w[Brewfile.base Brewfile.coordinator].each do |name|
  path = File.join(dir, name)
  instance_eval(File.read(path), path)
end
