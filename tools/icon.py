# Draws the app icon (needs playwright and Pillow)
import os,tempfile
os.chdir(os.path.dirname(os.path.abspath(__file__)))
tmp=os.path.join(tempfile.gettempdir(),'hush-icon.png')
from playwright.sync_api import sync_playwright
from PIL import Image
svg='''<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024"><defs><linearGradient id="s" x2="0" y2="1"><stop stop-color="#4a3a58"/><stop offset=".75" stop-color="#b8694c"/></linearGradient><radialGradient id="g"><stop stop-color="#e9a274" stop-opacity=".6"/><stop offset="1" stop-color="#e9a274" stop-opacity="0"/></radialGradient><clipPath id="c"><rect x="100" y="100" width="824" height="824" rx="186"/></clipPath></defs><g clip-path="url(#c)"><rect width="1024" height="1024" fill="url(#s)"/><circle cx="512" cy="500" r="360" fill="url(#g)"/><circle cx="512" cy="500" r="168" fill="#e8b088"/><path d="M100 660C260 570 380 600 520 650S800 690 924 600V924H100Z" fill="#5b3a49"/><path d="M100 770C300 690 480 760 640 750S850 700 924 730V924H100Z" fill="#33242f"/></g></svg>'''
with sync_playwright() as p:
    b=p.chromium.launch(); g=b.new_page(viewport={'width':1024,'height':1024}); g.set_content('<body style="margin:0">'+svg); g.screenshot(path=tmp,omit_background=True); b.close()
Image.open(tmp).save('../Hush.icns')
