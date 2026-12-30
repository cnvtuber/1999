import base64, pathlib
data=base64.b64decode(pathlib.Path("logo-cute.png.b64").read_text())
for out in ["LuluBrowser/Assets.xcassets/AppIcon.appiconset/icon-1024.png",
            "LuluBrowser/Assets.xcassets/OrangeLogo.imageset/logo.png"]:
    p=pathlib.Path(out); p.parent.mkdir(parents=True,exist_ok=True); p.write_bytes(data)
print("icon+logo",len(data))
