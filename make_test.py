#!/usr/bin/env python3
"""Builds test/ from the live pages. Run after any change to the live pages:  python3 make_test.py
The test copy talks to the separate TEST database, shows a red TEST banner, and keeps all of its
browser storage under a 'T:' prefix so it can never mix with the live app on the same device."""
import os, re, shutil
URL = 'https://htruqxptibogqgthlhdf.supabase.co'
KEY = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6Imh0cnVxeHB0aWJvZ3FndGhsaGRmIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTY2ODE1NDUsImV4cCI6MjExMjI1NzU0NX0.qnoiVHLxFe8lQSPx_SJOgCBiH1d6QNL-ga3LxbmfekE'
SHIM = ('<script>(function(){var P="T:",g=Storage.prototype.getItem,s=Storage.prototype.setItem,r=Storage.prototype.removeItem;'
  'Storage.prototype.getItem=function(k){return g.call(this,P+k)};Storage.prototype.setItem=function(k,v){return s.call(this,P+k,v)};'
  'Storage.prototype.removeItem=function(k){return r.call(this,P+k)};'
  'try{if(!g.call(localStorage,P+"cfg"))s.call(localStorage,P+"cfg",JSON.stringify({url:"%s",key:"%s"}))}catch(e){}'
  'document.addEventListener("DOMContentLoaded",function(){var b=document.createElement("div");b.textContent="TEST SYSTEM - practice data only - not the real inventory";'
  'b.style.cssText="position:fixed;top:0;left:0;right:0;z-index:99999;background:#c00;color:#fff;font:700 13px/22px sans-serif;text-align:center;pointer-events:none";'
  'document.body.appendChild(b);document.body.style.paddingTop="22px";document.title="TEST - "+document.title});})();</script>') % (URL, KEY)
shutil.rmtree('test', ignore_errors=True); os.makedirs('test')
for f in os.listdir('.'):
    if f.endswith('.html'):
        s = open(f, encoding='utf-8').read()
        s = re.sub(r'(<head[^>]*>)', lambda m: m.group(1) + SHIM, s, count=1, flags=re.I)
        open('test/' + f, 'w', encoding='utf-8').write(s)
    elif f.lower().endswith(('.png', '.jpg', '.jpeg', '.svg', '.json', '.ico')):
        shutil.copy(f, 'test/' + f)
print('test/ rebuilt:', sorted(os.listdir('test')))
