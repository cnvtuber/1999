from PIL import Image
import pathlib, base64, io
raw = base64.b64decode(pathlib.Path("lulu-avatar.b64").read_text())
src = Image.open(io.BytesIO(raw)).convert("RGB")
w,h = src.size; s=min(w,h)
src = src.crop(((w-s)//2,(h-s)//2,(w+s)//2,(h+s)//2)).resize((1024,1024))
out = pathlib.Path("LuluBrowser/Assets.xcassets/AppIcon.appiconset/icon-1024.png")
out.parent.mkdir(parents=True, exist_ok=True); src.save(out); print("icon", out)

av = pathlib.Path("LuluBrowser/Assets.xcassets/LuluAvatar.imageset")
av.mkdir(parents=True, exist_ok=True)
src.resize((512,512)).save(av/"lulu.png")
(av/"Contents.json").write_text('{"images":[{"filename":"lulu.png","idiom":"universal","scale":"1x"}],"info":{"author":"xcode","version":1}}')
print("avatar asset", av)
