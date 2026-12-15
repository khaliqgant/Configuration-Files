echo "Open apps to configure them correctly"

# BetterSnapTool: import full plist (individual defaults write keys get
# overwritten by BSTAppSettings blob, so we import the whole file instead)
echo "Configuring BetterSnapTool"
$dry cp ../resources/BetterSnapTool.plist ~/Library/Preferences/com.hegenberg.BetterSnapTool.plist

for app in RescueTime "Bartender 7" "Bartender 6" Postman Superhuman; do
    if [[ -d "/Applications/$app.app" ]]; then $dry open "/Applications/$app.app"; fi
done
