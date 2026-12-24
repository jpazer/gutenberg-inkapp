# Gutenberg InkApp

Browse and search public-domain [Project Gutenberg](https://www.gutenberg.org)
books on an Xteink X4 Pro running Licorice firmware, and download EPUBs to
read in the regular reader. Book lists come from the
[Gutendex API](https://gutendex.com); the EPUB files themselves download
from gutenberg.org. Unofficial.

## Features

- **Popular** — most-downloaded books first
- **Topics** — preset shelves (Children, Adventure, Science Fiction,
  Mystery, Romance, History, Philosophy, Poetry, and more)
- **Search** — by title or author words
- Book detail: author with years, subjects, summary, download count
- One-tap EPUB download (EPUB3 with images preferred); a checkmark marks
  books already downloaded, and tapping it downloads again
- Save folder choice: Downloads / Documents / Public

## Install

Download `gutenberg-0.1.1.xtapp` from the
[Releases page](https://github.com/jpazer/gutenberg-inkapp/releases),
copy it to the SD card, and install it from the file browser. Requires
Licorice firmware with InkApp API 2.33 and Wi-Fi.

## Limitations

- English, public-domain books only (`languages=en`, `copyright=false`),
  and only books that offer an EPUB.
- Depends on gutendex.com for lists/search; uncached searches can be
  very slow or time out entirely on their server. When that happens the
  app shows a "didn't reply" popup — tap it to retry.
- Large EPUBs (over the firmware's single-download size ceiling,
  roughly 8 MB) are fetched in 4 MB parts; if the server will not
  send a book in parts, the download fails with a tap-to-retry popup.
- Downloaded EPUBs open from the Bookshelf after exiting the app; the
  app cannot launch the stock reader itself.

## About

Built in conjunction with Muse (Meta AI) using AI pair-programming; design, testing, and product decisions by jpazer, with on-device testing on the Xteink X4 Pro.

MIT licensed — see [LICENSE](LICENSE). Version history in
[CHANGELOG.md](CHANGELOG.md).
