#!/usr/bin/env python3
"""Run app/index.lua under lupa with a stubbed Licorice ctx.

Run: ~/workspace/.venv-resume/bin/python tests/test_gutenberg.py
(lupa may segfault on shutdown after the pass line; harmless.)
"""
import json
import os

from lupa import LuaRuntime

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def book(bid, title, author='Austen, Jane', formats=None, **kw):
    b = {
        'id': bid, 'title': title,
        'authors': [{'name': author, 'birth_year': 1775,
                     'death_year': 1817}],
        'subjects': ['Love stories', 'England -- Fiction'],
        'bookshelves': [], 'languages': ['en'], 'copyright': False,
        'media_type': 'Text',
        'formats': formats or {
            'application/epub+zip':
                'https://www.gutenberg.org/ebooks/%d.epub3.images' % bid,
            'application/x-mobipocket-ebook':
                'https://www.gutenberg.org/ebooks/%d.kf8.images' % bid,
        },
        'download_count': 208430,
        'summaries': ['A summary of %s.' % title],
    }
    b.update(kw)
    return b


def listing(books, count=None, page=1):
    return json.dumps({
        'count': len(books) if count is None else count,
        'next': ('https://gutendex.com/books/?page=%d' % (page + 1))
                if count and count > page * 32 else None,
        'previous': None,
        'results': books,
    })


class Device:
    def __init__(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True,
                              encoding='latin-1')
        self.storage = {}
        self.files = {}
        self.folders = {'Downloads': {}, 'Documents': {}, 'Public': {}}
        self.requests = []      # (opts dict, callback)
        self.timers = []
        self.timers_all = []
        self.input_cb = None
        self.texts = []
        self.epoch = 1766500000
        self._build_ctx()
        src = open(os.path.join(ROOT, 'app/index.lua')).read()
        self.lua.execute(src)

    def table(self, obj):
        if isinstance(obj, dict):
            t = self.lua.table()
            for k, v in obj.items():
                t[k] = self.table(v)
            return t
        if isinstance(obj, list):
            t = self.lua.table()
            for i, v in enumerate(obj, 1):
                t[i] = self.table(v)
            return t
        return obj

    def _build_ctx(self):
        lua, dev = self.lua, self
        ctx = lua.table()
        self.ctx = ctx
        ctx['invalidate'] = lambda c=None: None
        ctx['quit'] = lambda c=None: None

        def after(c, ms, fn):
            dev.timers_all.append(fn)
            if ms == 1:
                dev.timers.append(fn)
            elif ms <= 250:
                fn()
        ctx['after'] = after
        ctx['budget'] = lua.table_from({'extend': lambda b=None: None})
        ctx['watchdog'] = lua.table_from({'feed': lambda b=None: None})
        ctx['longtask'] = lua.table_from({'feed': lambda b=None: None})
        ctx['screen'] = lua.table_from({'width': 480, 'height': 800})
        ctx['clock'] = lua.table_from(
            {'now': lambda c=None: lua.table_from(
                {'epoch_sec': dev.epoch})})

        fonts = lua.table()
        for name, lh, cw in [('small', 22, 9), ('medium', 28, 11),
                             ('large', 38, 15)]:
            f = lua.table()
            f['line_height'] = lh
            f['measure'] = (lambda w: lambda self_, s: len(s) * w)(cw)
            fonts[name] = f
        ctx['fonts'] = fonts

        storage = lua.table()
        storage['read'] = lambda s, name: dev.storage.get(name)
        storage['write'] = lambda s, name, data: \
            dev.storage.__setitem__(name, data) or True
        storage['remove'] = lambda s, name: dev.storage.pop(name, None)
        ctx['storage'] = storage

        def make_folder(store):
            fo = lua.table()
            fo['exists'] = lambda s, name: name in store
            fo['write'] = lambda s, name, data: \
                store.__setitem__(name, data) or True
            fo['append'] = lambda s, name, data: \
                store.__setitem__(name, store.get(name, '') + data) \
                or True
            fo['remove'] = lambda s, name: store.pop(name, None)
            return fo

        files = lua.table()
        files['read'] = lambda s, name, off=0, ln=None: \
            dev.files.get(name, '')[off:(off + ln) if ln else None] \
            if name in dev.files else None
        files['write'] = lambda s, name, data: \
            dev.files.__setitem__(name, data) or True
        files['append'] = lambda s, name, data: \
            dev.files.__setitem__(name, dev.files.get(name, '') + data) \
            or True
        files['remove'] = lambda s, name: dev.files.pop(name, None)
        files['exists'] = lambda s, name: name in dev.files
        files['size'] = lambda s, name: \
            len(dev.files[name]) if name in dev.files else None
        files['folder'] = lambda s, name: make_folder(dev.folders[name])
        ctx['files'] = files

        net = lua.table()
        net['keep_wifi'] = lambda s, ms=None: None

        def request(s, opts, cb):
            o = {'url': opts['url']}
            if opts['save']:
                o['save'] = opts['save']['name']
            if opts['headers']:
                o['headers'] = {k: opts['headers'][k]
                                for k in opts['headers'].keys()}
            if opts['timeout_ms']:
                o['timeout_ms'] = opts['timeout_ms']
            if opts['method']:
                o['method'] = opts['method']
            dev.requests.append((o, cb))
            handle = lua.table()
            handle['cancel'] = lambda h=None: None
            return handle
        net['request'] = request
        ctx['net'] = net

        js = lua.table()
        js['decode'] = lambda s, body: dev.table(json.loads(body))
        ctx['json'] = js

        inp = lua.table()

        def text(s, opts, cb):
            dev.input_cb = cb
            dev.input_title = opts['title']
        inp['text'] = text
        ctx['input'] = inp
        lua.globals()['ctx'] = ctx

    # -- driving helpers -------------------------------------------------
    def load(self):
        self.lua.globals()['on_load'](self.ctx)

    def respond(self, body='', status=200, headers=None, save_bytes=None,
                err=None):
        opts, cb = self.requests.pop(0)
        if save_bytes is not None:
            self.files[opts['save']] = save_bytes.decode('latin-1')
        resp = self.table({'status': status, 'body': body,
                           'headers': headers or {},
                           'err': err, 'error': err,
                           'saved': save_bytes is not None,
                           'bytes': len(save_bytes) if save_bytes else
                           len(body)})
        cb(self.ctx, resp)
        return opts

    def pump(self):
        while self.timers:
            self.timers.pop(0)()

    def draw(self):
        self.texts = []
        gg = self.lua.table()
        gg['clear'] = lambda s, c=None: None
        gg['text'] = lambda s, x, y, t, o=None: self.texts.append(t)
        gg['line'] = lambda s, *a: None
        gg['rect'] = lambda s, *a: None
        gg['circle'] = lambda s, *a: None
        gg['polygon'] = lambda s, *a: None
        self.lua.globals()['on_draw'](self.ctx, gg)
        return self.texts

    def tap(self, x, y):
        ev = self.table({'type': 'pointer', 'phase': 'up',
                         'x': x, 'y': y})
        self.lua.globals()['on_input'](self.ctx, ev)

    def key(self, k):
        ev = self.table({'type': 'key', 'phase': 'up', 'key': k})
        self.lua.globals()['on_input'](self.ctx, ev)


def check(cond, msg):
    if not cond:
        raise AssertionError(msg)
    print('ok -', msg)


# 1. Popular load: URL shape + rows drawn
dev = Device()
dev.load()
url = dev.requests[0][0]['url']
check(url.startswith('https://gutendex.com/books/?'), 'api base url')
check('languages=en' in url and 'copyright=false' in url,
      'english public-domain filter')
check('mime_type' not in url, 'no slow mime filter')
dev.respond(listing([book(1342, 'Pride and Prejudice'),
                     book(11, "Alice's Adventures in Wonderland",
                          'Carroll, Lewis')]))
texts = dev.draw()
check(any('Pride and Prejudice' in t for t in texts), 'popular row')
check(any('208,430 downloads' in t for t in texts), 'download count')

# 2. Detail + download with redirect, chunked copy, checkmark history
dev.tap(100, 140)  # first row -> detail
texts = dev.draw()
check(any('Love stories' in t for t in texts), 'detail subjects')
check(any('A summary of Pride' in t for t in texts), 'detail summary')
check(any(t == 'Download EPUB' for t in texts), 'detail download btn')
dev.tap(240, 658)  # download button
opts = dev.requests[0][0]
check(opts['url'].endswith('/1342.epub3.images'), 'epub3 url picked')
check('save' in opts, 'epub saved to temp file')
check('headers' not in opts, 'small book: single save, no Range')
dev.respond(status=302, headers={
    'location': 'https://www.gutenberg.org/cache/epub/1342/'
                'pg1342-images-3.epub'})
check(dev.requests[0][0]['url'].endswith('pg1342-images-3.epub'),
      'redirect followed by hand')
epub = b'PK\x03\x04' + b'x' * 40000
dev.respond(save_bytes=epub)
dev.pump()
saved = dev.folders['Downloads'].get(
    'Pride and Prejudice - Jane Austen.epub')
check(saved is not None and saved.encode('latin-1') == epub,
      'epub copied to Downloads, author flipped')
check('1342\tPride and Prejudice - Jane Austen.epub'
      in dev.storage.get('downloads.txt', ''), 'download history')
texts = dev.draw()
check(any(t == 'Exit app' for t in texts), 'completion screen')

# 3. Pagination across the 32-book API chunk
dev = Device()
dev.load()
dev.respond(listing([book(i, 'Book %d' % i) for i in range(1, 33)],
                    count=100))
for _ in range(4):  # 7 rows/page: ui page 5 starts at book 29..35
    dev.key('right')
check(dev.requests and 'page=2' in dev.requests[0][0]['url'],
      'paging past chunk fetches api page 2')
dev.respond(listing([book(i, 'Book %d' % i) for i in range(33, 65)],
                    count=100, page=2))
texts = dev.draw()
check(any('Book 33' in t for t in texts), 'second chunk rows shown')
check(any(t == '5/15' for t in texts), 'global page indicator')

# 4. Search via keyboard
dev = Device()
dev.load()
dev.respond(listing([book(1342, 'Pride and Prejudice')]))
dev.tap(300, 754)  # Search nav slot
check(dev.input_cb is not None, 'search keyboard opens')
dev.input_cb(dev.ctx, 'dickens tale')
url = dev.requests[0][0]['url']
check('search=dickens%20tale' in url, 'search param encoded')
dev.respond(listing([], count=0))
texts = dev.draw()
check(any('No books found' in t for t in texts), 'empty search notice')

# 5. Topics
dev = Device()
dev.load()
dev.respond(listing([book(1342, 'Pride and Prejudice')]))
dev.tap(180, 754)  # Topics nav slot
texts = dev.draw()
check(any(t == 'Children' for t in texts), 'topic list')
dev.tap(100, 140)  # first topic row
check('topic=children' in dev.requests[0][0]['url'], 'topic param')

# 6. Filename sanitize + clash numbering, epub picker scoring
dev = Device()
dev.folders['Downloads']['A_B_ Test_ - John Doe.epub'] = 'old'
dev.load()
dev.respond(listing([book(
    99, 'A/B: Test?', 'Doe, John',
    formats={
        'application/epub+zip':
            'https://www.gutenberg.org/ebooks/99.epub.noimages',
        'application/epub+zip; variant=x':
            'https://www.gutenberg.org/ebooks/99.epub3.images',
        'application/x-mobipocket-ebook':
            'https://www.gutenberg.org/ebooks/99.kf8.images',
    })]))
dev.tap(430, 140)  # row download icon
check(dev.requests[0][0]['url'].endswith('99.epub3.images'),
      'epub3+images preferred over plain epub')
dev.respond(save_bytes=b'PK\x03\x04hello')
dev.pump()
check('A_B_ Test_ - John Doe (2).epub' in dev.folders['Downloads'],
      'sanitized filename, clash gets (2)')

# 7. Settings folder radio persists
dev = Device()
dev.load()
dev.respond(listing([book(1342, 'Pride and Prejudice')]))
dev.tap(420, 754)  # Settings nav slot
dev.tap(100, 193)  # Documents radio row
check('folder=Documents' in dev.storage.get('config.txt', ''),
      'folder choice saved')

# 8. Non-EPUB download rejected
dev = Device()
dev.load()
dev.respond(listing([book(7, 'Some Book')]))
dev.tap(430, 140)
dev.respond(save_bytes=b'<html>not a book</html>')
dev.pump()
check(dev.folders['Downloads'] == {}, 'non-zip payload not saved')
texts = dev.draw()
check(any('not an' in t for t in texts), 'non-epub error shown')

# 9. Gutendex failure: clear message, no dangling colon, tap retries
dev = Device()
dev.load()
dev.respond(listing([book(1342, 'Pride and Prejudice')]))
dev.tap(300, 754)  # Search nav slot
dev.input_cb(dev.ctx, 'villaness')
dev.respond(body='', status=200)  # empty reply, as seen on device
texts = dev.draw()
joined = ' '.join(texts)
check("didn't reply" in joined and 'tap to retry' in joined,
      'clear gutendex failure message')
check('Unexpected reply' not in joined
      and not any(t.rstrip().endswith(':') for t in texts),
      'no dangling colon on empty detail')
dev.tap(240, 400)  # popup body -> retry same query
check(dev.requests
      and 'search=villaness' in dev.requests[0][0]['url'],
      'popup tap retries same search')
dev.respond(listing([book(1342, 'Pride and Prejudice')]))
texts = dev.draw()
check(any('Pride and Prejudice' in t for t in texts),
      'retry results shown')

# 10. HTTP error with empty body: same message, X dismisses, no retry
dev = Device()
dev.load()
dev.respond(body='', status=522)
texts = dev.draw()
check(any("didn't reply" in t for t in texts),
      'http 522 shows clear message')
dev.tap(430, 381)  # popup close X
texts = dev.draw()
check(not any("didn't reply" in t for t in texts),
      'close dismisses failure popup')
check(not dev.requests, 'close does not retry')

# 11. Large EPUB: limit_exceeded on single save -> Range parts
dev = Device()
dev.load()
dev.respond(listing([book(2701, 'Moby Dick', 'Melville, Herman')]))
dev.tap(430, 140)  # row download icon
dev.respond(status=302, headers={
    'location': 'https://www.gutenberg.org/cache/epub/2701/'
                'pg2701-images-3.epub'})
total = 8400000
dev.respond(err='http 200 %db, limit_exceeded' % total)
opts = dev.requests[0][0]
check(opts['url'].endswith('pg2701-images-3.epub'),
      'parts use final post-redirect url')
check(opts.get('headers', {}).get('Range') == 'bytes=0-4194303',
      'first part is a 4MB Range request')
check('timeout_ms' not in opts and 'method' not in opts,
      'ranged save starts with minimal header shape')
# firmware refuses that shape: ladder advances, same Range retried
dev.respond(err='invalid_argument')
opts = dev.requests[0][0]
check(opts.get('headers', {}).get('Range') == 'bytes=0-4194303'
      and opts.get('timeout_ms') == 60000,
      'invalid_argument advances to timeout shape')
epub = (b'PK\x03\x04' + b'0123456789abcdef' * 600000)[:total]
ranges = []
off = 0
while off < total:
    end = min(off + 4194304, total) - 1
    ranges.append(dev.requests[0][0]['headers']['Range'])
    dev.respond(status=206, save_bytes=epub[off:end + 1], headers={
        'content-range': 'bytes %d-%d/%d' % (off, end, total)})
    dev.pump()
    off = end + 1
check(ranges == ['bytes=0-4194303', 'bytes=4194304-8388607',
                 'bytes=8388608-8399999'],
      'three sequential part ranges')
saved = dev.folders['Downloads'].get('Moby Dick - Herman Melville.epub')
check(saved is not None and saved.encode('latin-1') == epub,
      'parts assembled into the exact EPUB')
texts = dev.draw()
check(any(t == 'Exit app' for t in texts),
      'completion screen after parts')

# 12. Server ignores Range (200): clean failure, partial removed,
# popup tap retries the download
dev = Device()
dev.load()
dev.respond(listing([book(2701, 'Moby Dick', 'Melville, Herman')]))
dev.tap(430, 140)
dev.respond(err='http 200 13613858b, limit_exceeded')
check('Range' in dev.requests[0][0].get('headers', {}),
      'limit failure falls back to parts')
dev.respond(status=200, save_bytes=b'PK\x03\x04' + b'x' * 1000)
dev.pump()
check(dev.folders['Downloads'] == {},
      'range-ignored: nothing saved')
texts = dev.draw()
joined = ' '.join(texts)
check('in parts' in joined and 'tap to retry' in joined,
      'range-ignored shows human message')
check('limit_exceeded' not in joined, 'raw firmware error hidden')
dev.tap(240, 400)  # popup body -> retry download
check(dev.requests
      and dev.requests[0][0]['url'].endswith('/2701.epub3.images')
      and 'headers' not in dev.requests[0][0],
      'popup tap retries download from single save')

print('ALL TESTS PASSED')
