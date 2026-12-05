-- Lays out the disk image window: icon view, background, icon positions.
-- usage: osascript layout.applescript <mount point> <saver name>
on run argv
	set mountPath to item 1 of argv
	set saverName to item 2 of argv
	tell application "Finder"
		set theDisk to (POSIX file mountPath) as alias
		open theDisk
		set win to container window of theDisk
		set current view of win to icon view
		set toolbar visible of win to false
		set statusbar visible of win to false
		set bounds of win to {200, 120, 860, 568}
		set opts to icon view options of win
		set arrangement of opts to not arranged
		set icon size of opts to 112
		set text size of opts to 13
		set background picture of opts to file ".background:background.tiff" of theDisk
		set position of item saverName of theDisk to {180, 215}
		set position of item "Screen Savers" of theDisk to {480, 215}
		update theDisk without registering applications
		delay 1
		close win
	end tell
end run
