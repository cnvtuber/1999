# 代码绘制橘子图标：暖白底、渐变橘身、高光、绿叶、果蒂（纯标准库写 PNG）
import base64, pathlib, struct, zlib, math
S=1024
def px(x,y):
    # warm white bg
    r,g,b=255,251,244
    cx,cy,rad=512,560,330
    d=math.hypot(x-cx,y-cy)
    if d<rad:
        t=(x+y)/(2*S)
        r=int(255-25*t); g=int(165-70*t); b=int(45-25*t)
        # highlight
        hd=math.hypot((x-380)/1.6,y-400)
        if hd<130:
            a=(1-hd/130)*0.55
            r=int(r+(255-r)*a); g=int(g+(255-g)*a); b=int(b+(255-b)*a)
        # pores
        if (x*7+y*13)%97==0:
            r=max(0,r-18); g=max(0,g-12)
    # leaf ellipse rotated approx
    lx,ly=x-620,y-215
    if (lx/190)**2+(ly/72)**2<1 and y<300:
        r,g,b=46,160,67
        if abs(ly+lx*0.12)<5: r,g,b=34,128,52
    # stem
    if 498<x<528 and 185<y<265:
        r,g,b=115,76,32
    return bytes((r,g,b))
raw=b"".join(b"\x00"+b"".join(px(x,y) for x in range(S)) for y in range(S))
def chunk(t,d):
    c=struct.pack(">I",len(d))+t+d
    return c+struct.pack(">I",zlib.crc32(t+d)&0xffffffff)
png=b"\x89PNG\r\n\x1a\n"+chunk(b"IHDR",struct.pack(">IIBBBBB",S,S,8,2,0,0,0))+chunk(b"IDAT",zlib.compress(raw,6))+chunk(b"IEND",b"")
out=pathlib.Path("LuluBrowser/Assets.xcassets/AppIcon.appiconset/icon-1024.png")
out.parent.mkdir(parents=True,exist_ok=True); out.write_bytes(png)
print("icon",out,len(png))
