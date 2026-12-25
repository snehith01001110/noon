#!/bin/bash
# Headless model probe, linked to the just-built private Debug objects. No app is
# launched, no window is created, and all transports, data and notifications are fixtures.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${ATLAS_PRIVATE_BUILD:?Set ATLAS_PRIVATE_BUILD to an isolated Debug derived-data directory}"
fixture_dir=$(mktemp -d /tmp/noon-sh4-store.XXXXXX)
trap 'rm -rf "$fixture_dir"' EXIT
products="$ATLAS_PRIVATE_BUILD/Build/Products/Debug"
objects="$ATLAS_PRIVATE_BUILD/Build/Intermediates.noindex/atlas.build/Debug/atlas.build/Objects-normal/arm64"
cat > "$fixture_dir/relay.py" <<'PY'
import base64,hashlib,json,sys
from pathlib import Path
root,name,identity=sys.argv[1:]; calls=Path(root)/(name+'-calls')
for line in sys.stdin:
    q=json.loads(line);method=q['method']
    with calls.open('a') as f:f.write(method+'\n')
    if method=='hello': result={'protocol_version':1,'runtime_version':'fixture','capabilities':['agent_identities_v1','files_find_v1','architecture_map_v1','host_folders_v1','project_setup_v1']+(['session_rename_v1','files_locate_v1'] if name=='local' else ['snapshot_etag_v1'] if name=='remote' else []),'host':{'home':'/remote/fixture'}}
    elif method=='snapshot':result={'projects':[{'id':identity,'name':name,'path':'/remote/fixture','folder_present':True}], 'drafts':[], 'sessions':[{'id':identity,'project_id':identity,'title':'fixture','provider':'Shell','program':'/bin/sh','args':[],'workspace':'/remote/workspace','branch':'atlas/fixture','state':'running','created_at':1,'attention':False,'agent_state':'working'}]+([{'id':'00000000-0000-0000-0000-0000000000c0','project_id':identity,'title':'fixture','provider':'Shell','program':'/bin/sh','args':[],'workspace':'/remote/copy','branch':'atlas/copy','state':'running','created_at':1,'attention':False,'copy_of':identity}] if name=='remote' else [])}
    # Each computer finds Claude Code at its own path (the task box's agent check).
    elif method=='providers':result=[{'name':'Claude Code','program':'/'+name+'/bin/claude','capabilities':['terminal','input','resize','interrupt','initial_prompt','observed_attention'],'structured_attention':True,'resume':False}]
    elif method=='session.start':
        (Path(root)/(name+'-start-params')).write_text(json.dumps(q['params']))
        result={'id':q['params']['id']}
    elif method=='project.add':result={'id':identity}
    elif method=='project.inspect':
        path=q['params']['path']
        kind='unborn' if path.endswith('/unborn') else 'folder' if '/plain' in path else 'repository'
        result={'kind':kind,'path':path,'root':path}
        if kind!='repository':result['plan']={'entries':2,'bytes':12,'heavy_folders':[],'has_gitignore':False,'identity':{'name':'Remote Fixture','email':'remote@example.invalid'},'branch':'main'}
    elif method=='project.setup':
        (Path(root)/(name+'-setup-params')).write_text(json.dumps(q['params']))
        result={'result':'started','operation_id':'fixture-setup'}
    elif method=='project.setup.cancel':
        (Path(root)/(name+'-setup-cancelled')).write_text('yes')
        result={'cancelled':True}
    elif method=='project.setup.operation':
        cancelled=(Path(root)/(name+'-setup-cancelled')).exists()
        holding=(Path(root)/(name+'-setup-hold')).exists()
        result={'operation_id':'fixture-setup','path':'/remote/plain','state':'cancelled' if cancelled else 'checking' if holding else 'done','cancellable':holding,'project':{'id':identity}}

    elif method=='host.folders':
        path=q.get('params',{}).get('path') or '/fixture/'+name
        if path=='/missing':
            print(json.dumps({'version':1,'id':q['id'],'error':{'code':'invalid_params','message':'Missing fixture folder'}}),flush=True);continue
        selected=path.endswith('/repo')
        result={'path':path,'folders':[] if selected else [{'name':'repo','path':path+'/repo','git_repository':True,'symlink':False,'readable':True}],'truncated':False,'git_repository':selected}
    elif method=='files.find':result={'root_path':'/fixture/'+name,'matches':[],'scanned':0}
    # TL3: what a reference ⌘-clicked in a terminal names (test_store_links.swift).
    elif method=='files.locate':
        names=[base64.b64decode(c).decode() for c in q['params']['candidates']]
        with (Path(root)/(name+'-locates')).open('a') as f:f.write(json.dumps([q['params']['base'],names])+'\n')
        here={'session':identity}
        known={'src/a.ts':(here,'src/a.ts','file'),'src':(here,'src','dir'),'src/b.ts':(here,'src/b.ts','file'),
               '/Users/ada/.claude/plan.md':('computer','Users/ada/.claude/plan.md','file'),'/etc/ssh':('computer','etc/ssh','dir'),
               '/dev/null':('computer','dev/null','other'),'/Users/ada/other/x.md':({'project':'unlisted'},'x.md','file')}
        busy=Path(root)/'locate-busy'
        if busy.exists():
            busy.unlink();print(json.dumps({'version':1,'id':q['id'],'error':{'code':'busy','message':'Busy'}}),flush=True);continue
        if '.git/config' in names:
            print(json.dumps({'version':1,'id':q['id'],'error':{'code':'invalid_params','message':'Files inside .git are not shown'}}),flush=True);continue
        hit=next((i for i,n in enumerate(names) if n.rstrip('/') in known),None)
        found=None
        if hit is not None:
            r,path,kind=known[names[hit].rstrip('/')]
            found={'candidate':hit,'root':r,'id':base64.b64encode(path.encode()).decode(),'kind':kind,'path':names[hit] if names[hit].startswith('/') else '/remote/workspace/'+path}
        result={'found':found,'observed_at':1}
    elif method=='project.architecture.refresh':result={'job':{'state':'idle','generation':0}}
    elif method=='agents.identities.set':
        (Path(root)/(name+'-names')).write_text(json.dumps(q['params']['agents']))
        if name=='local':(Path(root)/'agent-identities-v1.json').write_text(json.dumps({'schemaVersion':1,'agents':q['params']['agents']}))
        result={'saved':True}
    # A terminal's output poll (the shown task's): an empty page, as a runtime answers.
    elif method=='session.output':result={'chunks':[],'retention_bytes':0,'truncated':False,'more':False}
    else:result={}
    if method=='snapshot' and (Path(root)/(identity+'-no-project')).exists():result['projects']=[]
    if method=='snapshot' and (Path(root)/(identity+'-needs-input')).exists():result['sessions'][0].update(attention=True,agent_state='input')
    if method=='snapshot' and (Path(root)/(identity+'-stopped')).exists():result['sessions'][0]['state']='exited'
    if method=='snapshot' and 'if_changed_since' in q['params']:
        touch=Path(root)/(identity+'-touch')
        result['last_touches']={identity:json.loads(touch.read_text())} if touch.exists() else {}
        previous=q['params']['if_changed_since']
        inventory={key:value for key,value in result.items() if key!='last_touches'}
        inventory_tag=hashlib.sha256(json.dumps(inventory,sort_keys=True).encode()).hexdigest()
        touches_tag=hashlib.sha256(json.dumps(result['last_touches'],sort_keys=True).encode()).hexdigest()
        etag=inventory_tag+'.'+touches_tag
        if previous==etag:
            with calls.open('a') as f:f.write('snapshot-unchanged\n')
            result={'unchanged':True}
        elif previous and previous.split('.')[0]==inventory_tag:
            with calls.open('a') as f:f.write('snapshot-touches\n')
            result={'etag':etag,'last_touches':result['last_touches']}
        else:result={'etag':etag,'snapshot':result}
    print(json.dumps({'version':1,'id':q['id'],'result':result}),flush=True)
    if method=='shutdown':break
PY
# Every app object but the entry point (@main): the models now reach into views
# (PromptEditor's PromptKey, WorkspaceCanvasView), so a list of models doesn't link.
app_objects=()
for object in "$objects"/*.o; do
  [ "$(basename "$object")" = AtlasApp.o ] || app_objects+=("$object")
done
swiftc -swift-version 6 -parse-as-library -target arm64-apple-macos14.0 \
  -I "$products" -F "$products" -framework Sparkle -framework Metal -framework QuartzCore \
  -Xlinker -rpath -Xlinker "$products" scripts/test_store_hosts.swift scripts/test_store_links.swift \
  "${app_objects[@]}" \
  "$products/AtlasCore.o" "$products/AtlasTerminal.o" "$products/SwiftTerm.o" -o "$fixture_dir/store-hosts"
ATLAS_PRIVATE_REMOTE="$products/Noon.app/Contents/Resources/remote" "$fixture_dir/store-hosts" "$fixture_dir"
