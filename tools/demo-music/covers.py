from PIL import Image, ImageDraw, ImageFont
S=1400; band=300
focus={"Nocturnes":(0.42,0.5),"Waltzes":(0.5,0.5),"Etudes":(0.32,0.5),"Ballades":(0.5,0.28),"Preludes":(0.55,0.5),"Polonaises":(0.45,0.5)}
titles={"Nocturnes":"Nocturnes","Waltzes":"Waltzes","Etudes":"Études","Ballades":"The Four Ballades","Preludes":"Preludes","Polonaises":"Polonaises"}
art={"Nocturnes":"Van Gogh, The Starry Night (1889)","Waltzes":"Renoir, Bal du moulin de la Galette (1876)","Etudes":"Hokusai, The Great Wave off Kanagawa (c. 1831)","Ballades":"Friedrich, Wanderer above the Sea of Fog (1818)","Preludes":"Monet, Impression, Sunrise (1872)","Polonaises":"Turner, The Fighting Temeraire (1839)"}
didot="/System/Library/Fonts/Supplemental/Didot.ttc"; gill="/System/Library/Fonts/Supplemental/GillSans.ttc"
for k,(fx,fy) in focus.items():
    im=Image.open(f"paint/{k}.jpg").convert("RGB")
    W,H=im.size; side=min(W,H*S/(S-band)) if False else None
    # crop to S x (S-band) aspect
    ar=S/(S-band)
    if W/H>ar: cw,ch=int(H*ar),H
    else: cw,ch=W,int(W/ar)
    x=int(max(0,min(W-cw,fx*W-cw/2))); y=int(max(0,min(H-ch,fy*H-ch/2)))
    pic=im.crop((x,y,x+cw,y+ch)).resize((S,S-band),Image.LANCZOS)
    c=Image.new("RGB",(S,S),(244,238,226)); c.paste(pic,(0,band))
    d=ImageDraw.Draw(c)
    f1=ImageFont.truetype(gill,44,index=0); f2=ImageFont.truetype(didot,118,index=1)
    def ctr(t,f,yy,fill):
        w=d.textlength(t,font=f); d.text(((S-w)/2,yy),t,font=f,fill=fill)
    ctr("F R É D É R I C   C H O P I N",f1,58,(120,32,28))
    ctr(titles[k],f2,118,(30,26,24))
    d.line((560,band-14,840,band-14),fill=(176,140,72),width=3)
    c.save(f"cover-{k}.jpg",quality=90)
    print(k,art[k])
