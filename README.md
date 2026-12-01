# Ink News

An RSS / Atom news reader for the **Xteink X4 Classic / Pro** e-ink reader with the stock **XTOS
"Licorice"** firmware (Ink App platform). Built for a 480×800 black-and-white screen: cards
you page through with the side buttons or a swipe, pictures dithered for e-ink, and a lock screen
with a clock, the weather and news snippets.

<p>
  <img src="docs/portrait-news.png" width="200" alt="The news list">
  <img src="docs/portrait-comic.png" width="200" alt="A comic card">
  <img src="docs/portrait-lock-meteogram.png" width="200" alt="The lock screen with a meteogram">
  <img src="docs/portrait-catalog.png" width="200" alt="The feed catalog">
</p>

## Screenshots

All screenshots are from the [inkemu](https://pypi.org/project/inkemu/) emulator. The news items
are the sample data of the tests; the comic is [xkcd](https://xkcd.com) by Randall Munroe
(CC BY-NC 2.5).

### Portrait

| | | |
|:-:|:-:|:-:|
| <img src="docs/portrait-news.png" width="220"><br>News cards | <img src="docs/portrait-article.png" width="220"><br>Reading an article | <img src="docs/portrait-menu.png" width="220"><br>Menu |
| <img src="docs/portrait-comic.png" width="220"><br>A comic: the picture only | <img src="docs/portrait-comic-zoom.png" width="220"><br>Zoom: fit to width, scrolling | <img src="docs/portrait-filter.png" width="220"><br>Filter |
| <img src="docs/portrait-add-feed.png" width="220"><br>Sources: **+** adds a feed | <img src="docs/portrait-catalog.png" width="220"><br>The feed catalog | <img src="docs/portrait-catalog-comics.png" width="220"><br>A catalog section |
| <img src="docs/portrait-settings.png" width="220"><br>Settings | <img src="docs/portrait-refresh.png" width="220"><br>Refresh: battery, charger, set times | <img src="docs/portrait-screensaver.png" width="220"><br>Lock screen settings |

### Lock screen

A few of the combinations: clock font, effect and position, the date beside or below the time,
and the weather as a meteogram (at the bottom or above the news) or as text.

| | | |
|:-:|:-:|:-:|
| <img src="docs/portrait-lock-meteogram.png" width="220"><br>Meteogram at the bottom (48 h): rain bars, dotted snow, shaded nights, sunrise / sunset | <img src="docs/portrait-lock-meteogram-above.png" width="220"><br>Meteogram above the news (24 h), clock with shadow | <img src="docs/portrait-lock-text.png" width="220"><br>Weather as text, outline clock |

### Landscape

| | |
|:-:|:-:|
| <img src="docs/landscape-news.png" width="360"><br>News cards | <img src="docs/landscape-article.png" width="360"><br>Reading an article |
| <img src="docs/landscape-menu.png" width="360"><br>Menu | <img src="docs/landscape-settings.png" width="360"><br>Settings |
| <img src="docs/landscape-add-feed.png" width="360"><br>Adding a feed | <img src="docs/landscape-catalog.png" width="360"><br>The feed catalog |

### X4 Classic (buttons only)

Without a touchscreen the bottom bar becomes a legend of the four buttons.

| | | |
|:-:|:-:|:-:|
| <img src="docs/classic-news.png" width="220"><br>News cards: the selected one is framed | <img src="docs/classic-article.png" width="220"><br>Reading an article | <img src="docs/classic-article-menu.png" width="220"><br>Back: the article's menu |
| <img src="docs/classic-menu.png" width="220"><br>Back: the list's menu | <img src="docs/classic-settings.png" width="220"><br>Settings | <img src="docs/classic-controls.png" width="220"><br>Controls and button order |

## Features

- **News cards**: two or three short ones per screen, or one with its picture. Each card shows its
  exact date. Tap a card to read the article; tap ♡ to favourite it and the pin to keep it for later.
- **A catalog of ~250 checked feeds**: news by region (World, Europe, UK, USA, Japan, Asia, …)
  and by topic (politics, business, science, culture, fashion, …), tech, gaming, sports, webcomics
  and newspaper strips, weather for ~60 major cities, and popular subreddits. Tap **+** on the
  Sources page to open it, or to add any RSS / Atom address of your own.
- **Order**: *Mix* (sources take turns, the ones you favourite most come first), *Random*,
  *By source* or *Timeline*.
- **Filter** by category, source, date, read / unread, favourites, pinned or archived.
- **Pictures** made for e-ink: resized and greyscaled by an image service, then dithered on the
  reader. Comics show only their picture and can be zoomed: fit to page, width or height, a
  magnifier (−, +, 1:1), scrolling with the arrows, the edges or a drag.
- **Offline reading**: sync at home, read anywhere. After each refresh the app saves every item's
  card picture and a full-size greyscale copy; all zooming and screen turns work from that copy
  without a network. (*Settings → Storage → Download for offline*: off, card pictures, or both.)
- **Portrait or landscape**, switched from the bottom bar.
- **Works without a touchscreen** (X4 Classic): detected automatically, or chosen in
  *Settings → Controls*. Four buttons do everything: **Previous / Next** move (the selected card,
  the pages; ▲ / ▼ in menus and lists), **OK** opens or chooses, **Back** opens the menu with all
  other actions (refresh, filter, favourite, pin, …). The bottom bar sits above the buttons and
  shows what each one does; *Settings → Controls → Button order* matches it to your reader. Comics
  open fitted to the width, on a screen turned to suit the strip. *Settings → Controls → Button test* shows what each button sends; please include
  it in bug reports from readers we have not tested on.
- **Refreshing**: an interval on battery and another on a charger, set times of day (e.g. 3:00 and
  21:15), and retries when a refresh was missed because there was no network.
- **Lock screen**: a large clock, the date, the weather and a news snippet that changes every few
  minutes. The clock comes in six built-in segment and pen-stroke styles or 15 fonts (solid,
  outline, shadow or pop-art), three sizes and three positions; the date goes below or beside
  it. The weather (Open-Meteo, any city, °C or °F) is either a line of text (now, high, low, wind)
  or a **meteogram**: temperature hour by hour for the next 24, 36 or 48 hours over rain and snow
  bars, with nights shaded and sunrise / sunset times, above the news or at the bottom. With the
  meteogram the clock takes less room and the news snippet gets more. The lock screen fetches the
  weather itself every half hour.
- **Refresh weather** in the menu updates only the forecast, without refreshing every feed.
- **Storage**: the reader allows an app 512 files; the picture and article cache stays below that,
  oldest first (favourites and pins are kept), so settings and the weather can always be saved.
- **Fonts**: the reader's built-in font, or a `.ttf` from the card for languages it lacks glyphs for.

## Install on the reader

1. Download `inknews.xtapp` from the [Releases](../../releases) page, or build it (below).
2. Connect the reader by USB, switch it to USB mode, and copy `inknews.xtapp` to the **root** of
   its SD card. Eject it.
3. On the reader open **All Files**, set the filter to **All**, tap `inknews.xtapp` → **Install**.
4. Open **Ink News** from the drawer's **Ink App** row. On firmware older than build 26110701 that
   row is hidden: go to *Settings → About* and tap *Model* ten times.

To update, install a newer `inknews.xtapp` the same way; your sources and settings are kept.

## Build it yourself

You need Python 3.9 or newer and an internet connection for the first run.

```sh
python3 build.py                        # builds dist/inknews.xtapp
python3 build.py --install /path/to/SD  # builds it and copies it to the reader's SD card
python3 build.py --test                 # also runs the tests in the inkemu emulator first
```

`build.py` does everything inside this folder: it creates a virtual environment in `.venv/`,
installs the packer's dependencies (`cryptography`, `pillow`), downloads the packer
([`xtpack.py`](https://github.com/omer-faruq-xteink/touch-licorice-apps), MIT) into `.packer/`,
pinned to the version this release was built with, and packs `inknews/`.

**No account, key or `secrets.json` is needed.** Packages are encrypted for the reader's *public*
device key, which the packer carries, and Ink News uses only keyless services. If a firmware update
changes that key, installs fail with "Install failed"; then try `python3 build.py --latest`, which
uses the newest packer.

### Tests

`python3 build.py --test` runs `tests/` with [inkemu](https://pypi.org/project/inkemu/), a headless
emulator of the reader, against saved network answers in `tests/fixtures/` (offline).

### Icon

`inknews/icon.png` (96×96, 1 bit) is drawn by `tools/make_icon.py`:
`.venv/bin/python tools/make_icon.py`.

## Project layout

```
inknews/            the app: manifest.json, index.lua, lockscreen.lua, icon.png
inknews/data/       catalog.tsv: section, group, title, address, category (tab separated);
                    clockfont_*.txt: the lock screen clock fonts as outlines (+ their licenses)
docs/               the screenshots
tests/              emulator tests and their recorded network answers
tools/make_icon.py  draws the icon
tools/make_clockfonts.py  makes the clock fonts from Google Fonts (SIL OFL 1.1)
build.py            set up, test, pack, install
```

To add feeds to the catalog, add lines to `inknews/data/catalog.tsv`. The category (last column)
is one of `news tech science business culture sports gaming reddit comics weather custom`.

## Services used

All are free and need no key. Ink News sends them only the addresses it fetches.

- the feeds themselves (each publisher's own RSS / Atom);
- [images.weserv.nl](https://images.weserv.nl) and [imagecdn.app](https://imagecdn.app): resize
  pictures into small greyscale JPEGs (the only format the reader decodes);
- [Open RSS](https://openrss.org): subreddits as feeds (Reddit refuses feed requests without a login);
- [ComicCaster](https://comiccaster.xyz): feeds for GoComics newspaper strips;
- [Open-Meteo](https://open-meteo.com): the lock screen weather and the city search;
- BBC Weather: the city forecast feeds in the catalog.

News, pictures and comics belong to their publishers; Ink News only shows what their feeds offer.

## License

[MIT](LICENSE). The packer that `build.py` downloads is MIT licensed by its authors. The clock
fonts in `inknews/data/clockfont_*.txt` are outlines of fonts under the SIL Open Font License 1.1;
see `inknews/data/clockfonts_licenses.txt`.
