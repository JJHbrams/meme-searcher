import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {test} from 'node:test';
import {runInNewContext} from 'node:vm';

const script = readFileSync(new URL('../assets/search/google_images.js', import.meta.url), 'utf8');

function page({path = '/search', message = '', body = message, captcha = false, ready = 'complete'}) {
  const document = {
    body: {innerText: body}, readyState: ready, images: [], scripts: [],
    querySelector: () => captcha ? {} : null,
    querySelectorAll: s => s.includes('jsdata') ? [] : [{innerText:message}],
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

test('reads 32 exact grid rows including offscreen cards without opening previews', () => {
  const table={}, cards=[];
  for(let i=0;i<40;i++) {
    const row=[0,`image-${i}`,[`https://gstatic.com/thumb-${i}`,200,200],
      [`https://images.example/${i}.gif`,300,200],null,0,null,null,0,
      {'2003':[null,null,`https://arca.live/b/test/${i}`,`대사 ${i} ]; "quoted"`]}];
    table[`key-${i}`]=i%2 ? [1,row,null] : row;
    cards.push({getAttribute:()=>`XZxcdf;image-${i};key-${i} PFrTzf;_;other`,
      click:()=>{throw Error('must not click');}});
  }
  const document={body:{innerText:''},images:[],
    scripts:[{textContent:`window.data=${JSON.stringify(table)};`}],
    querySelector:()=>null,querySelectorAll:selector=>selector.includes('jsdata')?cards:[]};
  const response=JSON.parse(runInNewContext(script,{document,window:{},
    location:new URL('https://www.google.com/search'),URL}));
  assert.equal(response.status,'results');
  assert.equal(response.items.length,32);
  assert.equal(response.items[31].original,'https://images.example/31.gif');
  assert.equal(response.items[31].link,'https://arca.live/b/test/31');
  assert.equal(response.items[31].title,'대사 31 ]; "quoted"');
});

test('a data row for another grid image is never associated with this card',()=>{
  const row=[0,'wrong-image',['https://gstatic.com/thumb',200,200],
    ['https://images.example/wrong.gif',300,200],null,0,null,null,0,
    {'2003':[null,null,'https://arca.live/b/test/1','wrong title']}];
  const document={body:{innerText:''},images:[],readyState:'loading',
    scripts:[{textContent:JSON.stringify({'row-key':row})}],querySelector:()=>null,
    querySelectorAll:s=>s.includes('jsdata')?[{getAttribute:()=> 'XZxcdf;correct-image;row-key'}]:[]};
  assert.equal(JSON.parse(runInNewContext(script,{document,window:{},
    location:new URL('https://www.google.com/search'),URL})).status,'pending');
});
