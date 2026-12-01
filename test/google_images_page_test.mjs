import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {test} from 'node:test';
import {runInNewContext} from 'node:vm';

const script = readFileSync(new URL('../assets/search/google_images.js', import.meta.url), 'utf8');

function page({path = '/search', message = '', body = message, captcha = false, ready = 'complete'}) {
  const document = {
    body: {innerText: body}, readyState: ready, images: [],
    querySelector: () => captcha ? {} : null,
    querySelectorAll: () => [{innerText:message}],
  };
  return JSON.parse(runInNewContext(script, {
    document, window:{}, location:new URL('https://www.google.com' + path), URL,
  })).status;
}

test('completed results explicitly report a genuine zero in either search language', () => {
  assert.equal(page({message:'Your search - xqz - did not match any documents.'}), 'empty');
  assert.equal(page({message:'찾으신 내용에 대한 검색결과가 없습니다.'}), 'empty');
});

test('empty DOM, JS interstitial and a query echoed only in the header never prove zero', () => {
  for (const options of [{}, {body:'Enable JavaScript to continue.'},
    {body:'No results found for cats',message:''}, {message:'No results found',ready:'loading'}]) {
    assert.equal(page(options), 'pending');
  }
});

test('CAPTCHA takes precedence over an empty-results label', () => {
  assert.equal(page({path:'/sorry/index'}), 'captcha');
  assert.equal(page({captcha:true,message:'검색결과가 없습니다.'}), 'captcha');
});
