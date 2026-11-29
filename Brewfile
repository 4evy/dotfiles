require "json"

platform = OS.mac? ? "darwin" : "linux"
JSON.load_file(File.join(__dir__, "data/homebrew/tools.json")).each do |tool|
  brew(tool.fetch("formula")) if tool.fetch("platforms").include?(platform)
end

cask_args(appdir: "/Applications") if OS.mac?

tap("4evy/hide-disply-audio", "https://github.com/4evy/hide-disply-audio", trusted: true)

# Linux shell and everyday CLI packages are declared in home/deploy/nix/packages.nix
bundle = JSON.load_file(File.join(__dir__, "data/homebrew/bundle.json"))
install_group = lambda do |group|
  bundle.fetch(group).each do |package|
    next if package.key?("platforms") && !package.fetch("platforms").include?(platform)

    if package.key?("formula")
      brew(package.fetch("formula"))
    else
      cask(package.fetch("cask"))
    end
  end
end

install_group.call("toolchains")
brew("atuin", restart_service: true)
install_group.call("workstation")
brew("4evy/hide-disply-audio/hide-display-audio", args: ["HEAD"]) if OS.mac?
install_group.call("desktop")

# Evaluate private entries in the same Bundle DSL without copying the manifest
private_brewfile = File.expand_path("~/.config/homebrew/Brewfile.private")
instance_eval(File.read(private_brewfile), private_brewfile) if File.file?(private_brewfile)
