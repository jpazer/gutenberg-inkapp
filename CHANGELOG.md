# Changelog

## 0.1.2

Large EPUBs download in parts. Books over the firmware's
single-save size ceiling (a 13.6 MB book failed with
"limit_exceeded") now fall back to 4 MB HTTP Range parts
appended into the target file, with progress in the download
label. Download failures show a plain message with tap-to-retry
instead of the raw firmware error.

## 0.1.1

Clearer Gutendex failure popup: when a Popular/Topics/Search
request times out or returns an empty/garbled reply, it now says
"Gutendex didn't reply. Their server may be slow - tap to
retry." Tapping the popup re-runs the same query; the X
dismisses it.

## 0.1.0

First build. Popular / Topics / Search over the Gutendex API
(English, public-domain, EPUB only), book detail with subjects and
summary, EPUB download to Downloads/Documents/Public with
downloaded checkmarks.
