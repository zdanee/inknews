from pathlib import Path

from inkemu import Emu

ROOT = Path(__file__).resolve().parent.parent
APP = ROOT / "inknews"
FIXTURES = ROOT / "tests" / "fixtures" / "inknews"


def make(tmp_path):
    emu = Emu(str(APP), state_dir=tmp_path / "state", start_time="2026-11-29T09:00:00", fixtures_dir=str(FIXTURES))
    emu.wait("60s")          # the 6 default sources, fetched one after another
    return emu


def pick(emu, text):
    """Tap an option in a popup list, turning its pages ("More…") until it shows."""
    for _ in range(4):
        if emu.has_text(text):
            break
        more = next((t["text"] for t in emu.texts() if t["text"].startswith("More")), None)
        if not more:
            break
        emu.tap_text(more)
    emu.tap_text(text)


def test_loads_feeds_and_opens_article(tmp_path):
    emu = make(tmp_path)
    assert emu.has_text("Ink News")
    assert emu.has_text("Leaders agree on new climate")
    emu.tap_text("Leaders agree on new climate")
    assert emu.has_text("Back")
    assert emu.has_text("Link")
    emu.key("back")
    assert emu.has_text("Filter")
    assert emu.errors == []


def test_favourite_and_filter(tmp_path):
    emu = make(tmp_path)
    emu.tap_text("Leaders agree on new climate")
    archive = next(t for t in emu.texts() if t["text"] == "Archive")
    emu.tap(archive["x"] - 12 - 30, 38)   # the heart in the header, left of Archive
    emu.key("back")
    emu.tap_text("Filter")
    emu.tap_text("Favourites only")
    emu.tap_text("Show 1")
    assert emu.has_text("favourites")
    assert emu.has_text("Leaders agree on new climate")
    assert not emu.has_text("Rail strike called off")
    emu.tap_text("Filter")
    emu.tap_text("Favourites only")
    emu.tap_text("Category")
    pick(emu, "Comics")
    emu.tap_text("Show 2")
    assert emu.has_text("Sample Comic")
    assert emu.errors == []


def test_back_offers_leave_and_menu_closes_app(tmp_path):
    emu = make(tmp_path)
    emu.tap_text("Leaders agree on new climate")
    emu.key("back")                  # closes the article: handled by the app
    assert emu.pending is None and emu.has_text("Filter")
    emu.key("back")                  # nothing left to close: the host offers to leave
    assert emu.pending is not None and emu.has_text("Leave app?")
    emu.answer(False)
    emu.tap(446, 36)
    emu.tap_text("Close the app")
    assert emu.has_text("Close Ink News?")          # the firmware asks first
    emu.answer(False)
    assert emu.running
    emu.wait("1s")
    if not emu.has_text("Close the app"):
        emu.tap(446, 36)
    emu.tap_text("Close the app")
    emu.answer(True)
    assert not emu.running
    assert emu.errors == []


def test_buttons_mode_close_the_app(tmp_path):
    emu = make_classic(tmp_path)
    emu.key("back")                                 # the menu
    emu.key("left")                                 # from the first row up: the last, Close the app
    emu.key("ok")
    assert emu.has_text("Close Ink News?")
    emu.answer(True)                                # (the harness turns OK on a focused Yes into this)
    assert not emu.running
    assert emu.errors == []


def test_turning_keeps_the_card_on_top(tmp_path):
    emu = make(tmp_path)
    emu.tap(432, 760)
    emu.tap(432, 760)                # page 3
    top = min((t for t in emu.texts() if t["x"] == 24 and 80 <= t["y"] <= 140), key=lambda t: t["y"])["text"]
    emu.tap(144, 760)                # to landscape
    assert emu.has_text(top)
    emu.tap(240, 440)                # back to portrait
    assert emu.has_text(top)
    emu.tap_text(top)                # the article has the same switch
    emu.tap(144, 760)
    assert emu.shot().size == (800, 480)
    assert emu.has_text("Archive")
    emu.tap(240, 440)
    assert emu.shot().size == (480, 800)
    assert emu.errors == []


def test_zoom_controls(tmp_path):
    emu = make(tmp_path)
    emu.tap_text("Filter")
    emu.tap_text("Category")
    pick(emu, "Comics")
    emu.tap(400, 760)                # Show
    emu.tap_text("Sample Comic")
    # the zoom row: page / width / height icons (centres 42, 100, 158), then -, +, 1:1
    row = next(t for t in emu.texts() if t["text"] == "1:1")["y"] + 12
    emu.tap_text("1:1")              # needs the full-size copy: offline it cannot be fetched
    assert "Downloading the full-size picture…" in emu.toasts or "The full-size picture is not available" in emu.toasts
    emu.tap(100, row)                # fit to width
    emu.wait("5s")                   # offline: the resizers have no fixture, so no zoomed picture
    assert emu.has_text("Zoomed picture not available")
    emu.key("down")                  # side buttons scroll (here: stay on the only step)
    row = next(t for t in emu.texts() if t["text"] == "1:1")["y"] + 12
    emu.tap(42, row)                 # back to the page
    assert not emu.has_text("Zoomed picture not available")
    assert emu.errors == []


def test_missed_refresh_is_retried(tmp_path):
    nofix = tmp_path / "nofix"       # no fixtures: every request fails, as with no network
    nofix.mkdir()
    emu = Emu(str(APP), state_dir=tmp_path / "state", start_time="2026-11-29T09:00:00", fixtures_dir=str(nofix))
    emu.wait("90s")
    assert any("offline" in t["text"] for t in emu.texts())       # the header says the refresh was missed
    bbc = lambda: sum("feeds.bbci.co.uk/news" in l for l in emu.log)
    first = bbc()
    emu.tap(446, 36)
    emu.tap_text("Settings")
    emu.tap_text("Refresh")
    assert emu.has_text("Try again after")
    assert any(t["text"].startswith("missed at") for t in emu.texts())
    emu.tap_text("Exit")
    emu.wait("56m")                  # the refresh was missed at about 09:00; now about 09:58
    assert bbc() == first            # the default retry is 1 h after the miss
    emu.wait("4m")
    assert bbc() > first
    assert emu.errors == []


def test_refresh_at_set_times(tmp_path):
    emu = make(tmp_path)             # 09:00 + 90 s: the first refresh is done
    emu.tap(446, 36)
    emu.tap_text("Settings")
    emu.tap_text("Refresh")
    emu.tap_text("On battery")
    emu.tap_text("Manual")           # only the set time refreshes now
    if not emu.has_text("+ Add a time"):
        emu.key("down")
    emu.tap_text("+ Add a time")
    emu.type_text("9:30")
    assert emu.has_text("09:30")
    emu.tap_text("Exit")
    bbc = lambda: sum("feeds.bbci.co.uk/news" in l for l in emu.log)
    first = bbc()
    emu.wait("25m")                  # 09:26
    assert bbc() == first
    emu.wait("6m")                   # 09:32: past the set time
    assert bbc() > first
    assert emu.errors == []


def sub_of(emu, label):
    """The small line under a settings row's label."""
    texts = sorted(emu.texts(), key=lambda t: (t["y"], t["x"]))
    row = next(t for t in texts if t["text"] == label)
    return next(t["text"] for t in texts if t["y"] > row["y"] and abs(t["x"] - row["x"]) < 4)


def test_feed_catalog(tmp_path):
    emu = make(tmp_path)
    emu.tap(446, 36)
    emu.tap_text("Settings")
    emu.tap_text("Sources & categories")
    emu.tap(442, 37)                 # "+" at the top right
    assert emu.has_text("Add feed address (RSS / Atom)")
    emu.tap_text("Suggested feeds (catalog)")
    for section in ("News by region", "News by topic", "Tech", "Gaming", "Sports", "Comics", "Weather"):
        assert emu.has_text(section), section
    emu.tap_text("Sports")           # 20 feeds: its groups first
    assert emu.has_text("Football (soccer)") and emu.has_text("Motorsport")
    emu.tap_text("General")
    emu.tap_text("BBC Sport")        # tick: fetched a moment later
    emu.wait("5s")
    assert any("feeds.bbci.co.uk/sport/rss.xml" in l for l in emu.log)
    emu.key("back")
    assert "1 added" in sub_of(emu, "General")
    emu.key("back")
    assert "1 added" in sub_of(emu, "Sports")
    emu.tap_text("Sports")
    emu.tap_text("General")
    emu.tap_text("BBC Sport")        # untick: removed again
    emu.key("back")
    emu.key("back")
    assert "added" not in sub_of(emu, "Sports")
    emu.tap_text("Gaming")           # 12 feeds: shown at once, under their group headings
    assert emu.has_text("News") and emu.has_text("IGN")
    assert emu.errors == []


def test_pictures_are_saved_for_offline_after_a_refresh(tmp_path):
    emu = make(tmp_path)             # the first refresh is done; nothing was opened
    resizer = [l for l in emu.log if "images.weserv.nl" in l or "imagecdn.app" in l]
    # the comic's card picture and its full-size copy (up to 2400 px) were both asked for
    assert any("w%3D432" in l or "w=432" in l for l in resizer), resizer[:3]
    assert any("w=2400" in l for l in resizer), resizer[:3]
    assert emu.errors == []


def make_classic(tmp_path):
    """An X4 Classic: no touchscreen (device.json, as the harness leaves it)."""
    files = tmp_path / "state" / "files"
    files.mkdir(parents=True)
    (files / "device.json").write_text('{"model": "x4", "touch": false}')
    return make(tmp_path)


def test_buttons_mode_list_article_and_menus(tmp_path):
    emu = make_classic(tmp_path)
    for label in ("Previous", "Next", "Open", "Menu"):          # the bottom bar is a button legend
        assert emu.has_text(label), label
    assert not emu.has_text("Filter")                          # no touch buttons in the header
    emu.key("right")                                           # the second card
    emu.key("ok")
    assert emu.has_text("Close") and emu.has_text("Today: Light Rain, Minimum")
    emu.key("back")                                            # the article's menu
    assert emu.has_text("Article") and emu.has_text("Back to the list")
    emu.key("ok")                                              # Favourite (the cursor starts there)
    emu.key("back")
    assert emu.has_text("Unfavourite")
    emu.key("back")                                            # close the menu
    emu.key("ok")                                              # close the article
    assert emu.has_text("Open")
    emu.key("back")                                            # the list's menu
    assert emu.has_text("Settings") and emu.has_text("Close the app")
    emu.key("left")                                            # from the first row up: wraps to the last
    emu.key("left")                                            # ... Settings
    emu.key("ok")
    assert emu.has_text("Controls") and emu.has_text("buttons (detected)")
    assert emu.errors == []


def test_buttons_mode_controls_and_button_test(tmp_path):
    emu = make_classic(tmp_path)
    emu.key("back")
    emu.key("left")
    emu.key("left")
    emu.key("ok")                                              # Settings
    for _ in range(3):                                         # Sources, Refresh, Screensaver, Controls
        emu.key("right")
    emu.key("ok")                                              # Controls
    assert any("touchscreen: no (emulated)" in t["text"] for t in emu.texts())
    emu.key("right")
    emu.key("right")                                           # Button test
    emu.key("ok")
    emu.key("ok")
    assert any("key=ok" in t["text"] for t in emu.texts())
    emu.key("back")
    emu.key("back")                                            # twice: leaves the test
    assert emu.has_text("Button test") and emu.has_text("This reader")
    assert emu.errors == []


def test_rotate_shortcut_and_order(tmp_path):
    emu = make(tmp_path)
    assert emu.has_text("Sun 29 Nov 2026") or emu.has_text("Sat 28 Nov 2026")   # exact date on the cards
    emu.tap(144, 760)                # screen-turn shortcut
    assert emu.shot().size == (800, 480)
    emu.tap(240, 440)                # same slot in landscape
    assert emu.shot().size == (480, 800)
    emu.tap(446, 28)
    emu.tap_text("Settings")
    emu.tap_text("Order")
    emu.tap_text("Timeline")
    assert emu.has_text("Timeline")
    emu.key("back")
    assert emu.has_text("Leaders agree on new climate")   # the newest item opens the timeline
    assert emu.errors == []


def test_archive_and_unarchive(tmp_path):
    emu = make(tmp_path)
    emu.tap_text("Leaders agree on new climate")
    emu.tap_text("Archive")
    assert not emu.has_text("Leaders agree on new climate")
    emu.tap_text("Filter")
    emu.tap_text("Archived (show archived news)")
    emu.tap_text("Show 1")
    emu.tap_text("Leaders agree on new climate")
    emu.tap_text("Unarchive")
    assert not emu.has_text("Leaders agree on new climate")
    emu.tap_text("Filter")
    emu.tap_text("Reset filter")
    emu.tap_text("Show 9")
    assert emu.has_text("Leaders agree on new climate")
    assert emu.errors == []


def test_weather_on_lockscreen(tmp_path):
    emu = make(tmp_path)
    emu.tap(446, 28)
    emu.tap_text("Settings")
    emu.tap_text("Screensaver")
    if not emu.has_text("Show weather"):
        emu.key("down")              # next page of the list
    emu.tap_text("Show weather")
    emu.type_text("Budapest")
    emu.wait("1s")
    emu.tap_text("Budapest, Budapest, HU")
    emu.wait("2s")
    emu.lock()
    emu.wait("2s")
    assert emu.has_text("Light rain")
    assert emu.errors == []


def test_meteogram_on_lockscreen(tmp_path):
    files = tmp_path / "state" / "files"
    files.mkdir(parents=True)
    (files / "settings.json").write_text('{"weather": {"on": true, "name": "Budapest", "lat": 47.5, "lon": 19.04,'
                                         ' "unit": "C", "view": "graph", "hours": 48, "gpos": "bottom"}}')
    emu = make(tmp_path)
    emu.lock()
    emu.wait("2s")
    assert emu.has_text("Budapest")
    assert emu.has_text("rain 4.8 mm, snow 2.3 cm")    # the totals of the next 48 hours (fixture)
    assert emu.has_text("Mon") and emu.has_text("Tue")  # midnights
    assert emu.has_text("15:56")                        # a sunset (UTC+1)
    assert not emu.has_text("Light rain")               # the text forecast is replaced
    assert emu.errors == []


def test_weather_saved_when_storage_full(tmp_path, monkeypatch):
    """The reader allows 512 files; a cache that filled them kept weather.json from being made, so
    the meteogram stayed 'not loaded yet'. Cached files now make room (PIC.make_room)."""
    monkeypatch.setattr(Emu, "storage_quota", (128 * 1024 * 1024, 120))
    files = tmp_path / "state" / "files"
    files.mkdir(parents=True)
    (files / "settings.json").write_text('{"weather": {"on": true, "name": "Budapest", "lat": 47.5, "lon": 19.04,'
                                         ' "unit": "C", "view": "graph", "hours": 48, "gpos": "bottom"}}')
    for k in range(119):                 # old cached pictures nobody refers to: the quota is full
        (files / f"i-{k:08x}.jpg").write_bytes(b"\xff\xd8\xff")
    emu = Emu(str(APP), state_dir=tmp_path / "state", start_time="2026-11-29T09:00:00", fixtures_dir=str(FIXTURES))
    emu.wait("60s")
    assert (files / "weather.json").exists()
    assert len(list(files.iterdir())) <= 120
    emu.lock()
    emu.wait("2s")
    assert emu.has_text("rain 4.8 mm, snow 2.3 cm")    # the meteogram is drawn
    assert emu.errors == []


def test_settings_and_lockscreen(tmp_path):
    emu = make(tmp_path)
    emu.tap(446, 28)
    emu.tap_text("Settings")
    emu.tap_text("Sources & categories")
    assert emu.has_text("BBC World")
    assert emu.has_text("CNN International")
    emu.tap_text("Exit")             # the bottom bar leaves the settings at once
    assert emu.has_text("Filter") and not emu.has_text("Settings")
    emu.tap(446, 36)
    emu.tap_text("Settings")
    emu.tap_text("Storage")
    assert emu.has_text("Cached per source")
    emu.lock()
    emu.wait("2s")
    assert emu.has_text("Sunday, 29 November 2026")
    assert emu.errors == []


def hold_key(emu, key, ms=800):
    """A long press as the harness sends it: key down, time passes, key up (emu.key sends both at once)."""
    emu.lua_exec(f'on_input(ctx, {{type = "key", key = "{key}", phase = "down", time_ms = 0}})')
    emu.advance(ms)
    emu.lua_exec(f'on_input(ctx, {{type = "key", key = "{key}", phase = "up", time_ms = {ms}}})')
    emu.advance(50)


def presses(emu, key, n):
    for _ in range(n):
        emu.key(key)


def test_buttons_mode_text_entry(tmp_path):
    emu = make_classic(tmp_path)
    emu.key("back")
    emu.key("left")
    emu.key("left")
    emu.key("ok")                                              # Settings
    emu.tap_text("Refresh")
    if not emu.has_text("+ Add a time"):
        emu.key("down")
    emu.tap_text("+ Add a time")
    # the form, on the 123 set (" 0123456789.,:-+/"), the wheel on "0"
    assert emu.has_text("Refresh every day at (HH:MM)")
    assert emu.has_text("0 / 300")
    presses(emu, "right", 2); emu.key("ok")                    # 2
    emu.key("left"); emu.key("ok")                             # 1
    presses(emu, "right", 11); emu.key("ok")                   # :
    presses(emu, "left", 11); emu.key("ok")                    # 1
    presses(emu, "right", 4); emu.key("ok"); emu.key("ok")     # 5 5
    emu.key("back")                                            # delete one
    assert emu.has_text("21:15") and emu.has_text("5 / 300")
    hold_key(emu, "right")                                     # set: #+=
    hold_key(emu, "left")                                      # back to 123
    assert emu.has_text("21:15") and emu.has_text("5 / 300")
    hold_key(emu, "ok")                                        # done
    assert emu.has_text("21:15") and emu.has_text("+ Add a time")
    # again, cancelled with a long Back: nothing added
    emu.tap_text("+ Add a time")
    presses(emu, "right", 2); emu.key("ok")
    hold_key(emu, "back")
    assert emu.has_text("+ Add a time") and not emu.has_text("Refresh every day at (HH:MM)")
    assert not emu.has_text("21:15 ") and emu.errors == []
