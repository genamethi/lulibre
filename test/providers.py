#!/usr/bin/env python3
"""Packaged request adapters against recorded responses, without network or a library."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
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
if input.queue then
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
print(json.encode(out))
'''


class Providers(unittest.TestCase):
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


if __name__ == '__main__':
    unittest.main()
