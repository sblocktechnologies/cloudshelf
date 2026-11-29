# Square, full-bleed painting covers with two lines of large type, readable at thumbnail size.
from PIL import Image, ImageDraw, ImageFont, ImageFilter
S=1400; M=96
focus={"Nocturnes":(0.42,0.5),"Waltzes":(0.5,0.5),"Etudes":(0.32,0.5),"Ballades":(0.5,0.30),"Preludes":(0.55,0.5),"Polonaises":(0.45,0.5)}
titles={"Nocturnes":"Nocturnes","Waltzes":"Waltzes","Etudes":"Études","Ballades":"Ballades","Preludes":"Preludes","Polonaises":"Polonaises"}
avenir="/System/Library/Fonts/Avenir Next.ttc"
small=ImageFont.truetype(avenir,62,index=2); big=ImageFont.truetype(avenir,168,index=5)
def tracked(d,xy,t,f,fill,track):
    x,y=xy
    for ch in t:
        d.text((x,y),ch,font=f,fill=fill); x+=d.textlength(ch,font=f)+track
for k,(fx,fy) in focus.items():
    im=Image.open(f"paint/{k}.jpg").convert("RGB"); W,H=im.size; side=min(W,H)
    x=int(max(0,min(W-side,fx*W-side/2))); y=int(max(0,min(H-side,fy*H-side/2)))
    c=im.crop((x,y,x+side,y+side)).resize((S,S),Image.LANCZOS).convert("RGBA")
    shade=Image.new("RGBA",(S,S),(0,0,0,0)); sd=ImageDraw.Draw(shade)
    for yy in range(560):
        a=int(170*(1-yy/560)**1.6); sd.line((0,yy,S,yy),fill=(8,10,16,a))
    c=Image.alpha_composite(c,shade)
    glow=Image.new("RGBA",(S,S),(0,0,0,0)); gd=ImageDraw.Draw(glow)
    tracked(gd,(M+4,M),"CHOPIN",small,(0,0,0,150),14); gd.text((M-4,M+62),titles[k],font=big,fill=(0,0,0,150))
    c=Image.alpha_composite(c,glow.filter(ImageFilter.GaussianBlur(14))); d=ImageDraw.Draw(c)
    tracked(d,(M+4,M),"CHOPIN",small,(255,255,255,235),14)
    d.text((M-4,M+62),titles[k],font=big,fill=(255,255,255,255))
    c.convert("RGB").save(f"cover-{k}.jpg",quality=90)
