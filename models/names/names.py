"""Figure names, read from the game's Model.swift (enum Animal)."""
import os,re
M=os.path.join(os.path.dirname(os.path.abspath(__file__)),"..","..","FigureShelf.swiftpm","Model.swift")
def names():
    s=open(M).read(); e=s[s.index("enum Animal: String"):s.index("var id: String { rawValue }",s.index("enum Animal: String"))]
    keys=[k.strip() for l in re.findall(r"^\s*case (.+)$",e,re.M) for k in l.split(",")]
    n=s[s.index("var name: String {"):]; n=n[:n.index("default:")]
    d=dict(re.findall(r'case \.(\w+): "([^"]+)"',n))
    return {k:d.get(k,k[0].upper()+k[1:]) for k in keys}
