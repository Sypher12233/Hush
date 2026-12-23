# Rebuilds ../card.html from card.src.html with the fonts embedded. Run `npm install` in this folder first.
import base64,subprocess,json,os
os.chdir(os.path.dirname(os.path.abspath(__file__)))
q=json.loads(subprocess.check_output(['node','-e',"console.log(JSON.stringify(require('../quotes.js')))"]))
assert len({x['f'] for x in q})==len(q) and len({x['id'] for x in q})==len(q)
print(len(q),'quotes; unique backgrounds',len({(x['bg'],x['c'][0]) for x in q}),'longest',max(len(x['t'].split()) for x in q))
css=''
for x in q:
    s=x['f'].lower().replace(' ','-'); b=open(f"node_modules/@fontsource/{s}/files/{s}-latin-{x['w']}-normal.woff2",'rb').read()
    css+=f"@font-face{{font-family:'{x['f']}';font-weight:{x['w']};src:url(data:font/woff2;base64,{base64.b64encode(b).decode()})}}\n"
h=open('card.src.html').read().replace('/*FONTS*/',css); open('../card.html','w').write(h); print(len(h)//1024,'KB')
