# Frame capture, saver thumbnails, and DMG distribution packaging.

DMG := $(TOOLS_DIR)/$(NAME).dmg

.PHONY: frame thumbnail dmg

frame: $(TOOLS_DIR)/asciine-render
	$(TOOLS_DIR)/asciine-render --size 1512x982 --scale 2 --times 14.5 --out $(TOOLS_DIR)/frame.png

thumbnail: $(TOOLS_DIR)/asciine-render
	$(TOOLS_DIR)/asciine-render --size 720x450 --scale 1 --times 14.5 --no-hud --out $(TOOLS_DIR)/thumb.png
	sips -z 180 288 $(TOOLS_DIR)/thumb.png --out Resources/thumbnail.png >/dev/null
	sips -z 360 576 $(TOOLS_DIR)/thumb.png --out Resources/thumbnail@2x.png >/dev/null

$(TOOLS_DIR)/dmg-bg.tiff: $(TOOLS_DIR)/asciine-render $(TOOLS_DIR)/dmg-background
	$(TOOLS_DIR)/asciine-render --size 660x420 --scale 2 --times 14.5 --no-hud --out $(TOOLS_DIR)/dmg-frame.png
	$(TOOLS_DIR)/dmg-background $(TOOLS_DIR)/dmg-frame.png $(TOOLS_DIR)/dmg-bg.png 1
	$(TOOLS_DIR)/dmg-background $(TOOLS_DIR)/dmg-frame.png $(TOOLS_DIR)/dmg-bg@2x.png 2
	tiffutil -cathidpicheck $(TOOLS_DIR)/dmg-bg.png $(TOOLS_DIR)/dmg-bg@2x.png -out $@

dmg: $(SAVER) $(TOOLS_DIR)/dmg-bg.tiff
	rm -rf $(TOOLS_DIR)/dmg $(DMG) $(TOOLS_DIR)/rw.dmg
	mkdir -p $(TOOLS_DIR)/dmg/.background
	cp -R $(SAVER) $(TOOLS_DIR)/dmg/
	ln -s "/Library/Screen Savers" "$(TOOLS_DIR)/dmg/Screen Savers"
	cp $(TOOLS_DIR)/dmg-bg.tiff $(TOOLS_DIR)/dmg/.background/background.tiff
	hdiutil create -quiet -srcfolder $(TOOLS_DIR)/dmg -volname "$(NAME)" -fs HFS+ -format UDRW $(TOOLS_DIR)/rw.dmg
	hdiutil attach -quiet -nobrowse -noautoopen -mountpoint $(TOOLS_DIR)/mnt $(TOOLS_DIR)/rw.dmg
	osascript Tools/dmg/layout.applescript "$(CURDIR)/$(TOOLS_DIR)/mnt" "$(NAME).saver"
	sync; hdiutil detach -quiet $(TOOLS_DIR)/mnt
	hdiutil convert -quiet $(TOOLS_DIR)/rw.dmg -format UDZO -imagekey zlib-level=9 -o $(DMG)
	rm -f $(TOOLS_DIR)/rw.dmg
	@echo "built $(DMG)"
