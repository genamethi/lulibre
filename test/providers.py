#!/usr/bin/env python3
"""Packaged request adapters against recorded responses, without network or a library."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
import unittest

BIN = str(Path(sys.argv.pop(1)).resolve())
FIXTURES = Path(__file__).resolve().parent / 'fixtures/providers'
CASES = {'crossref': ('crossref', '10.1038/nphys1170'),
         'crossref-title': ('crossref-list', 'Measured measurement'),
         'zbmath': ('zbmath', '1012.6008'),
         'openalex': ('openalex', '10.1038/nphys1170'),
         'openlibrary': ('openlibrary', '9780980200447')}
SCRIPT = r'''
local json, net, service = require "dkjson", require "net", require "net.service"
utils.exec = function() error("external processes forbidden") end
require("curl").req = function() error("network forbidden") end
local f <close> = assert(io.open(os.getenv("PROVIDER_INPUT")))
local input = assert(json.decode(f:read("a")))
local s = assert(service.services[input.name])
s.how.pace = 0
if input.badpredicate then s.how.batchable = function() error("fixture batch predicate failure") end end
if input.hide_lxp then
  package.loaded.lxp = nil
  package.preload.lxp = function() error("fixture parser not installed") end
end
local parser_counts
if input.track_lxp then
  local real = require "lxp"
  parser_counts = { opened=0, closed=0 }
  package.loaded.lxp = { new=function(...)
    local parser = real.new(...)
    parser_counts.opened = parser_counts.opened + 1
    return setmetatable({}, { __index=function(_, method)
      return function(_, ...)
        if method == "close" then parser_counts.closed = parser_counts.closed + 1 end
        return parser[method](parser, ...)
      end
    end })
  end }
end
local calls = {}
net.get = function(url, mail)
  calls[#calls+1] = {url=url, mail=mail}
  if input.dynamic then
    if input.name == "crossref" then
      local items = {}
      local function add(key)
        key = key:gsub("%%(%x%x)", function(h) return string.char(tonumber(h,16)) end)
        items[#items+1] = {DOI=key, title={"Title "..key}}
      end
      if url:find("?", 1, true) then
        for key in url:gmatch("doi:([^,&]+)") do add(key) end
        return json.encode {status="ok", ["message-type"]="work-list",
          message={items=items, ["total-results"]=#items}}, 200
      end
      add(assert(url:match("/works/(.+)$")))
      return json.encode {status="ok", ["message-type"]="work", message=items[1]}, 200
    end
    local books = {}
    for key in url:gmatch("ISBN:([^,&]+)") do books["ISBN:"..key] = {title="Book "..key} end
    return json.encode(books), 200
  end
  return input.body, input.code or 200, input.retry
end
local out = {calls=calls}
if input.legacy then
  out.fields = s.how.record(input.body)
elseif input.queue then
  out.results = {}
  service.ask_all(input.name, input.keys, function(key, answer, why)
    out.results[key] = {answer=answer, why=why}
  end)
  out.kept_results = {}
  for _, key in ipairs(input.keys) do
    local answer = service.kept(input.name, key)
    out.kept_results[key] = answer == nil and json.null or answer
  end
elseif input.cache then
  local key = input.keys[1]
  out.answer, out.why = service.ask(input.name, key)
  out.kept = service.kept(input.name, key)
  input.body, input.code = input.valid, 200
  out.recovered, out.asked = service.ask(input.name, key)
  out.cached, out.again = service.ask(input.name, key)
else
  out.answers, out.why, out.hold = s.how.request(input.keys, "fixture@example.org")
  if out.answers then
    out.fields = {}
    for key, answer in pairs(out.answers) do
      if answer then out.fields[key] = s.how.record(answer, key) end
    end
  end
end
out.parser_counts = parser_counts
print(json.encode(out))
'''


class ProviderRunner(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='lulibre-providers-')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.script = self.root / 'providers.lua'
        self.script.write_text(SCRIPT)
        self.env = os.environ | {"XDG_CONFIG_HOME": str(self.root / 'config'),
            "XDG_DATA_HOME": str(self.root / 'data'), "XDG_STATE_HOME": str(self.root / 'state'),
            "LULIBRE_LOG": str(self.root / 'app.log'), "PROVIDER_INPUT": str(self.root / 'input.json')}
        self.serial = 0

    def run_provider(self, name, body='', keys=None, expected_exit=0, **options):
        self.serial += 1
        (self.root / 'input.json').write_text(json.dumps(dict(name=name, body=body,
            keys=keys or [CASES[name][1]], **options)))
        result = subprocess.run([BIN, '--clean', '-L', str(self.root / 'absent-library'), '-o',
            'path.netdb=' + str(self.root / ('net%d.db' % self.serial)), 'run', str(self.script)],
            cwd=self.root, env=self.env, capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode, expected_exit, result.stderr + result.stdout)
        return json.loads(result.stdout.strip().splitlines()[-1])

    def fixture(self, name, all_books=False):
        body = (FIXTURES / (CASES[name][0] + '.json')).read_text()
        if name == 'openlibrary' and not all_books:
            data = json.loads(body)
            body = json.dumps({'ISBN:' + CASES[name][1]: data['ISBN:' + CASES[name][1]]})
        return body

class Providers(ProviderRunner):
    def test_real_records_and_request_identity(self):
        for name, (_, key) in CASES.items():
            with self.subTest(name=name):
                r = self.run_provider(name, self.fixture(name))
                self.assertTrue(r['answers'][key])
                self.assertTrue(r['fields'][key]['title'])
                self.assertEqual(len(r['calls']), 1)
                self.assertEqual(r['calls'][0]['mail'], 'fixture@example.org')
        r = self.run_provider('crossref-title', self.fixture('crossref-title'), ['Title & other?'])
        self.assertIn('query.bibliographic=Title%20%26%20other%3F', r['calls'][0]['url'])
        self.assertIs(r['answers']['Title & other?'], False)

    def test_broken_json_and_envelopes_are_errors(self):
        for name in CASES:
            for body in ['', ' ', '{', '<html>Failure</html>', 'null', 'false', '42', '[]', '{}',
                         '{"error":"maintenance"}', self.fixture(name) + ' trailing',
                         self.fixture(name) + '{}']:
                with self.subTest(name=name, body=body[:40]):
                    if name == 'openlibrary' and body == '{}':
                        continue  # documented empty collection, covered below
                    r = self.run_provider(name, body)
                    self.assertNotIn('answers', r)
                    self.assertIn('unreadable reply', r['why'])

    def test_invalid_nested_records_and_mismatched_ids(self):
        examples = {
            'crossref': [{'status':'ok','message-type':'work','message':{'DOI':'different'}},
                         {'status':'ok','message-type':'work','message':{'DOI':'10.1038/nphys1170','title':[42]}}],
            'crossref-title': [{'status':'ok','message-type':'work-list','message':{'items':{}}},
                               {'status':'ok','message-type':'work-list','message':{'items':[False]}},
                               {'status':'error','message-type':'work-list','message':{'items':[]}}],
            'zbmath': [{'result':None}, {'result':{}}, {'result':[{}]}, {'result':[False]},
                       {'result':[], 'status':{'status_code':500,'execution_bool':False}}],
            'openalex': [{'id':'W1','doi':'https://doi.org/different'},
                         {'id':'W1','doi':'https://doi.org/10.1038/nphys1170','authorships':[False]}],
            'openlibrary': [{'ISBN:9780980200447':None}, {'ISBN:9780980200447':{}},
                            {'ISBN:unexpected':{'title':'Wrong book'}},
                            {'ISBN:9780980200447':{'title':'Valid title','authors':[False]}}]}
        for name, examples_for_name in examples.items():
            for value in examples_for_name:
                with self.subTest(name=name, value=value):
                    r = self.run_provider(name, json.dumps(value))
                    self.assertNotIn('answers', r)
                    self.assertIn('unreadable reply', r['why'])

    def test_errors_do_not_poison_cache_and_explicit_retry_recovers(self):
        for name, (_, key) in CASES.items():
            with self.subTest(name=name):
                r = self.run_provider(name, '{"error":"unavailable"}', cache=True, valid=self.fixture(name))
                self.assertNotIn('answer', r)
                self.assertNotIn('kept', r)
                self.assertIn('unreadable', r['why'])
                self.assertTrue(r['recovered'])
                self.assertTrue(r['asked'])
                self.assertEqual(r['cached'], r['recovered'])
                self.assertFalse(r['again'])
                self.assertEqual(len(r['calls']), 2)

    def test_documented_missing_records(self):
        for name in CASES:
            if name == 'openlibrary':
                r = self.run_provider(name, '{}')
            elif name == 'crossref-title':
                continue  # collection route: only a valid result list establishes absence
            elif name == 'zbmath':
                r = self.run_provider(name, (FIXTURES / 'zbmath-missing.json').read_text(), code=404)
            else:
                r = self.run_provider(name, 'not found', code=404)
            self.assertIs(r['answers'][CASES[name][1]], False)
        for name, value in [('crossref-title', {'status':'ok','message-type':'work-list','message':{'items':[]}}),
                            ('zbmath', {'result':[], 'status':{'status_code':200,'execution_bool':True}})]:
            r = self.run_provider(name, json.dumps(value))
            self.assertIs(r['answers'][CASES[name][1]], False)
        for name in ('openlibrary', 'crossref-title', 'zbmath'):
            r = self.run_provider(name, 'not found', code=404)
            self.assertNotIn('answers', r)
            self.assertTrue(r['why'])

    def test_rate_limits_do_not_retry(self):
        for name in CASES:
            for code in (429, 503):
                r = self.run_provider(name, 'pause', code=code, retry='600')
                self.assertNotIn('answers', r)
                self.assertEqual(r['hold'], '600')
                self.assertEqual(len(r['calls']), 1)

    def test_openlibrary_maps_batch_by_exact_bibkey(self):
        keys = ['0385472579', 'missing', '9780980200447']
        r = self.run_provider('openlibrary', self.fixture('openlibrary', all_books=True), keys)
        self.assertIn('bibkeys=ISBN:0385472579,ISBN:missing,ISBN:9780980200447&', r['calls'][0]['url'])
        self.assertEqual(r['fields']['9780980200447']['title'], 'Slow reading')
        self.assertEqual(r['fields']['0385472579']['title'], 'Zen speaks: shouts of nothingness')
        self.assertIs(r['answers']['missing'], False)
        for key in ('9780980200447', '0385472579'):
            self.assertEqual(list(json.loads(r['answers'][key])), ['ISBN:' + key])
        data = json.loads(self.fixture('openlibrary', all_books=True))
        data['ISBN:0385472579']['title'] = False
        r = self.run_provider('openlibrary', json.dumps(data), keys, queue=True)
        self.assertTrue(all('answer' not in v and 'unreadable' in v['why'] for v in r['results'].values()))
        self.assertTrue(all(v is None for v in r['kept_results'].values()))

    def test_openlibrary_queue_batches_twenty_and_deduplicates(self):
        keys = [str(1000000000000 + i) for i in range(21)]
        r = self.run_provider('openlibrary', keys=keys + keys[:2], queue=True, dynamic=True)
        self.assertEqual(len(r['calls']), 2)
        self.assertEqual([c['url'].count('ISBN:') for c in r['calls']], [20, 1])
        self.assertEqual(set(r['results']), set(keys))
        self.assertTrue(all(v['answer'] for v in r['results'].values()))

    def test_crossref_maps_batch_by_doi_and_rejects_incomplete_lists(self):
        keys = ['10.1038/NPHYS1170', '10.5555/missing', '10.1038/nphys1171']
        body = (FIXTURES / 'crossref-list.json').read_text()
        r = self.run_provider('crossref', body, keys)
        self.assertTrue(r['answers'][keys[0]])
        self.assertIs(r['answers'][keys[1]], False)
        self.assertTrue(r['answers'][keys[2]])
        self.assertEqual(r['fields'][keys[0]]['title'], 'Measured measurement')
        self.assertIn('filter=doi:10.1038/NPHYS1170,doi:10.5555/missing,doi:10.1038/nphys1171&rows=3&select=',
                      r['calls'][0]['url'])
        for modification in ('truncated', 'duplicate', 'unexpected', 'malformed', 'count_missing'):
            data = json.loads(body)
            if modification == 'truncated': data['message']['total-results'] = 3
            elif modification == 'duplicate': data['message']['items'][1] = data['message']['items'][0]
            elif modification == 'unexpected': data['message']['items'][0]['DOI'] = '10.5555/other'
            elif modification == 'malformed': data['message']['items'][0]['title'] = 42
            else: del data['message']['total-results']
            with self.subTest(modification=modification):
                r = self.run_provider('crossref', json.dumps(data), keys, queue=True)
                self.assertTrue(all(v is None for v in r['kept_results'].values()))
                self.assertTrue(all('unreadable' in v['why'] for v in r['results'].values()))
        empty = {'status':'ok', 'message-type':'work-list', 'message':{'items':[], 'total-results':0}}
        r = self.run_provider('crossref', json.dumps(empty), keys)
        self.assertTrue(all(v is False for v in r['answers'].values()))

    def test_crossref_queue_batches_twenty_and_sends_punctuation_alone(self):
        keys = ['10.5555/a,b'] + ['10.5555/normal%d' % i for i in range(22)]
        keys += ['10.5555/c,d', '10.5555/has space']
        r = self.run_provider('crossref', keys=keys + keys[:2], queue=True, dynamic=True)
        self.assertEqual(len(r['calls']), 5)
        self.assertIn('/works/10.5555/a%2Cb', r['calls'][0]['url'])
        self.assertEqual(r['calls'][1]['url'].count('doi:'), 20)
        self.assertEqual(r['calls'][2]['url'].count('doi:'), 2)
        self.assertIn('/works/10.5555/c%2Cd', r['calls'][3]['url'])
        self.assertIn('/works/10.5555/has%20space', r['calls'][4]['url'])
        self.assertEqual(set(r['results']), set(keys))
        self.assertTrue(all(v['answer'] for v in r['results'].values()))
        self.assertTrue(all(v for v in r['kept_results'].values()))

    def test_batch_predicate_failure_settles_queued_callers(self):
        keys = ['one', 'two', 'three']
        r = self.run_provider('crossref', keys=keys, queue=True, badpredicate=True, expected_exit=1)
        self.assertEqual(r['calls'], [])
        self.assertEqual(set(r['results']), set(keys))
        self.assertTrue(all('predicate failure' in v['why'] for v in r['results'].values()))
        self.assertTrue(all(v is None for v in r['kept_results'].values()))

    def test_crossref_batch_rate_limits_and_route_errors_never_retry(self):
        keys = ['10.5555/one', '10.5555/two']
        for code in (404, 429, 503):
            r = self.run_provider('crossref', 'error', keys, code=code, retry='600')
            self.assertNotIn('answers', r)
            self.assertEqual(len(r['calls']), 1)
            if code != 404: self.assertEqual(r['hold'], '600')


ATOM = '{http://www.w3.org/2005/Atom}'
AX = '{http://arxiv.org/schemas/atom}'
OS = '{http://a9.com/-/spec/opensearch/1.1/}'


class Arxiv(ProviderRunner):
    keys = ['0704.0001', 'hep-th/9901001']

    def feed(self, single=False):
        feed = ET.parse(FIXTURES / 'arxiv.xml').getroot()
        if single:
            feed.remove(feed.findall(ATOM + 'entry')[1])
            feed.find(OS + 'totalResults').text = '1'
            feed.find(OS + 'itemsPerPage').text = '1'
        return feed

    def xml(self, feed):
        # ElementTree deliberately renames prefixes: readers must use namespaces.
        return ET.tostring(feed, encoding='unicode')

    def run_arxiv(self, body=None, keys=None, **options):
        if body is None: body = (FIXTURES / 'arxiv.xml').read_text()
        return self.run_provider('arxiv', body, keys=keys or self.keys, **options)

    def test_real_feed_and_standalone_cached_entries(self):
        r = self.run_arxiv()
        self.assertEqual(len(r['calls']), 1)
        self.assertIn('max_results=2&id_list=0704.0001,hep-th/9901001', r['calls'][0]['url'])
        self.assertEqual(r['fields']['0704.0001']['pages'], 37)
        self.assertIn('C. Balázs', r['fields']['0704.0001']['authors'])
        self.assertEqual(r['fields']['hep-th/9901001']['pubdate'], '1999-01-01')
        for key in self.keys:
            node = ET.fromstring(r['answers'][key])
            self.assertEqual(node.tag, ATOM + 'entry')
            self.assertIsNotNone(node.find(AX + 'primary_category'))

    def test_namespace_prefixes_cdata_entities_and_extension_metadata(self):
        feed = self.feed(single=True)
        entry = feed.find(ATOM + 'entry')
        entry.find(ATOM + 'title').text = 'A & B < C — numerical &#x41;'
        extension = ET.SubElement(entry, '{urn:lulibre:test}extra', {'{urn:lulibre:test}attribute':'a & b'})
        extension.text = 'Preserved <metadata>'
        xml = self.xml(feed).replace('A &amp; B &lt; C — numerical &amp;#x41;',
                                     '<![CDATA[A & B < C —]]> numerical &#x41;')
        r = self.run_arxiv(xml, keys=self.keys[:1])
        self.assertEqual(r['fields']['0704.0001']['title'], 'A & B < C — numerical A')
        node = ET.fromstring(r['answers']['0704.0001'])
        extra = node.find('{urn:lulibre:test}extra')
        self.assertEqual(extra.text, 'Preserved <metadata>')
        self.assertEqual(extra.attrib['{urn:lulibre:test}attribute'], 'a & b')

    def test_malformed_xml_is_not_a_missing_record(self):
        good = (FIXTURES / 'arxiv.xml').read_text()
        for bad in ['', ' ', '<html>unavailable</html>', '<feed>', good[:-12], good + '<extra/>',
                    good.replace('</title>', '</wrong>', 1),
                    good.replace('Calculation', 'Calculation &undefined;', 1),
                    '<!DOCTYPE feed [<!ENTITY x "expanded">]>' + good[good.index('<feed'):],
                    good.replace('0704.0001v2', '0704.0001v2&broken;', 1)]:
            with self.subTest(body=bad[:35]):
                r = self.run_arxiv(bad, queue=True)
                self.assertTrue(all(v is None for v in r['kept_results'].values()))
                self.assertTrue(all('unreadable reply from arXiv' in v['why'] for v in r['results'].values()))

    def test_counts_identity_and_required_fields_fail_the_entire_batch(self):
        for modification in ['count', 'count_missing', 'offset', 'page', 'duplicate', 'foreign',
                             'title', 'author', 'published', 'duplicate_title', 'wrong_namespace']:
            feed = self.feed()
            entries = feed.findall(ATOM + 'entry')
            if modification == 'count': feed.find(OS + 'totalResults').text = '3'
            elif modification == 'count_missing': feed.remove(feed.find(OS + 'totalResults'))
            elif modification == 'offset': feed.find(OS + 'startIndex').text = '1'
            elif modification == 'page': feed.find(OS + 'itemsPerPage').text = '1'
            elif modification == 'duplicate': entries[1].find(ATOM + 'id').text = entries[0].find(ATOM + 'id').text
            elif modification == 'foreign': entries[1].find(ATOM + 'id').text = 'https://example.org/abs/hep-th/9901001'
            elif modification == 'duplicate_title':
                ET.SubElement(entries[1], ATOM + 'title').text = 'Duplicate'
            elif modification == 'wrong_namespace': entries[1].find(ATOM + 'title').tag = '{urn:wrong}title'
            else: entries[1].remove(entries[1].find(ATOM + modification))
            with self.subTest(modification=modification):
                r = self.run_arxiv(self.xml(feed), queue=True)
                self.assertTrue(all(v is None for v in r['kept_results'].values()))
                self.assertTrue(all('unreadable' in v['why'] for v in r['results'].values()))

    def test_atom_error_feed_is_failure_and_explicit_retry_recovers(self):
        feed = self.feed(single=True)
        entry = feed.find(ATOM + 'entry')
        entry.find(ATOM + 'id').text = 'http://arxiv.org/api/errors#incorrect_id_format'
        entry.find(ATOM + 'title').text = 'Error'
        r = self.run_arxiv(self.xml(feed), keys=self.keys[:1], cache=True, valid=self.xml(self.feed(single=True)))
        self.assertNotIn('answer', r)
        self.assertNotIn('kept', r)
        self.assertIn('API error feed', r['why'])
        self.assertTrue(r['asked'])
        self.assertEqual(r['recovered'], r['cached'])
        self.assertFalse(r['again'])
        self.assertEqual(len(r['calls']), 2)

    def test_complete_empty_feed_is_a_valid_negative_record(self):
        body = (FIXTURES / 'arxiv-missing.xml').read_text()
        r = self.run_arxiv(body, keys=['2401.99999'], cache=True, valid=self.xml(self.feed(single=True)))
        self.assertIs(r['answer'], False)
        self.assertIs(r['kept'], False)
        self.assertIs(r['cached'], False)
        self.assertFalse(r['asked'])
        self.assertEqual(len(r['calls']), 1)

    def test_versioned_and_unversioned_response_identifiers(self):
        r = self.run_arxiv(keys=['0704.0001v2', 'hep-th/9901001v3'])
        self.assertTrue(all(r['answers'].values()))
        feed = self.feed(single=True)
        entry = feed.find(ATOM + 'entry')
        entry.find(ATOM + 'id').text = 'https://arxiv.org/abs/0704.0001'
        r = self.run_arxiv(self.xml(feed), keys=self.keys[:1])
        self.assertTrue(r['answers']['0704.0001'])
        r = self.run_arxiv(keys=['0704.0001v1', 'hep-th/9901001v3'], queue=True)
        self.assertTrue(all(v is None for v in r['kept_results'].values()))
        self.assertTrue(all('version' in v['why'] for v in r['results'].values()))

    def test_http_errors_and_pauses_do_not_become_missing_or_retry(self):
        for code in [404, 429, 500, 503]:
            r = self.run_arxiv('error', code=code, retry='600')
            self.assertNotIn('answers', r)
            self.assertEqual(len(r['calls']), 1)
            if code in (429, 503): self.assertEqual(r['hold'], '600')

    def test_legacy_cached_fragments_remain_readable(self):
        body = """<entry><id>http://arxiv.org/abs/1012.6008v1</id><published>2010</published>
        <title>A &amp; B</title><author><name>Ben Green</name></author>
        <arxiv:primary_category term="math.NT"/></entry>"""
        r = self.run_arxiv(body, legacy=True)
        self.assertEqual(r['fields']['title'], 'A & B')
        self.assertEqual(r['fields']['pubdate'], '2010')
        self.assertEqual(r['fields']['authors'], 'Ben Green')
        self.assertEqual(r['fields']['tags'], 'math/number-theory')
        self.assertEqual(r['calls'], [])

    def test_parsers_close_on_success_syntax_errors_and_callback_errors(self):
        good = (FIXTURES / 'arxiv.xml').read_text()
        for body in [good, '<feed>', '<a><b></a>',
                     '<!DOCTYPE feed [<!ENTITY x "expanded">]>' + good[good.index('<feed'):],
                     '<a>' * 70 + '</a>' * 70]:
            with self.subTest(body=body[:30]):
                r = self.run_arxiv(body, track_lxp=True)
                self.assertGreater(r['parser_counts']['opened'], 0)
                self.assertEqual(r['parser_counts']['opened'], r['parser_counts']['closed'])
                if body != good: self.assertIn('unreadable', r['why'])

    def test_missing_parser_is_reported_before_request_and_other_services_work(self):
        r = self.run_arxiv(hide_lxp=True)
        self.assertNotIn('answers', r)
        self.assertIn('LuaExpat', r['why'])
        self.assertEqual(r['calls'], [])
        r = self.run_provider('openalex', self.fixture('openalex'), hide_lxp=True)
        self.assertTrue(r['answers'][CASES['openalex'][1]])


if __name__ == '__main__':
    unittest.main()
