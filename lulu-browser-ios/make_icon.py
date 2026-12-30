import base64, pathlib
# Stdlib-only: decode pre-generated PNGs (no Pillow / pip needed on CI).
icon = pathlib.Path("LuluBrowser/Assets.xcassets/AppIcon.appiconset/icon-1024.png")
icon.parent.mkdir(parents=True, exist_ok=True)
icon.write_bytes(base64.b64decode(pathlib.Path("icon-1024.png.b64").read_text()))
print("icon", icon, icon.stat().st_size)
av = pathlib.Path("LuluBrowser/Assets.xcassets/LuluAvatar.imageset")
av.mkdir(parents=True, exist_ok=True)
(av / "lulu.png").write_bytes(base64.b64decode(pathlib.Path("lulu-512.png.b64").read_text()))
(av / "Contents.json").write_text('{"images":[{"filename":"lulu.png","idiom":"universal","scale":"1x"}],"info":{"author":"xcode","version":1}}')
print("avatar asset", av)
