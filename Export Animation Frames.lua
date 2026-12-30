-- Standalone Aseprite 1.3 script. Export animation tags or a whole timeline.
-- Automatic mode merges each top-level group, or the visible canvas when ungrouped.
-- Any group named Preview (case-insensitive) is excluded, even when nested.
local title = "Export Animation Frames"
local fs, ui, params = app.fs, app.isUIAvailable, app.params or {}
local scopes = {"Auto (groups or canvas)", "Selected groups", "Leaf groups", "Merged canvas", "Slices"}
local scopeIds = {"auto","selected","leaves","canvas","slices"}
local splits = {"Merge groups", "Separate layers", "Selected layers"}
local splitIds = {"merge","layers","selected"}
local formats = {"Sprite sheets", "Individual PNGs", "Sheets and individual PNGs"}
local formatIds = {"sheet","frames","both"}
local ranges = {"Leaf tags", "All tags including parents", "Full timeline", "Selected tags"}
local rangeIds = {"leaf","all","timeline","selected"}

local function indexOf(t, x)
  for i, value in ipairs(t) do if value == x then return i end end
  error("Unknown option: " .. tostring(x), 0)
end

-- Use ASCII ranges: Lua character classes follow Windows' current code page.
local function trim(s) return (s:gsub("^[ \t\r\n]+", ""):gsub("[ \t\r\n]+$", "")) end
local function lower(s) return (s:gsub("[A-Z]",string.lower)) end
local function check(ok, msg) if not ok then error(msg, 0) end end
local function clean(name)
  local s = trim(name):gsub('[<>:"/\\|?*%z\1-\31]', "_"):gsub("[. ]+$", "")
  local stem = lower(s:match("^[^.]+") or "")
  check(s ~= "" and stem ~= "con" and stem ~= "nul" and stem ~= "prn" and stem ~= "aux"
    and not stem:match("^com%d$") and not stem:match("^lpt%d$"), "Invalid output name: " .. name)
  return s
end

-- Keep the document order. A chosen group is an export target even when
-- hidden or locked. All its descendants still use their own visibility.
local function scan(sprite)
  local tree = {nodes={}, groups={}, choices={}, leaves={}, slices={}, byName={}, helpers=false}
  local function visit(parent, owner)
    local hasGroups = false
    local counts, layerCounts = {}, {}
    for i, l in ipairs(parent.layers) do
      local key = lower(trim(l.name))
      local blocked = l.isReference or (l.isGroup and key == "preview")
      local helper = not l.isGroup and (key == "reference" or key == "guides")
      local n = {layer=l, parent=owner, visible=l.isVisible, blocked=blocked, helper=helper}
      tree.nodes[#tree.nodes+1] = n
      if helper then tree.helpers=true end
      if not blocked and l.isGroup then
        hasGroups = true
        counts[key] = (counts[key] or 0)+1
        local name = trim(l.name)
        if name == "" then name = "Group_"..i end
        n.label = name
        n.name = name .. (counts[key]>1 and "_"..counts[key] or "")
        n.path = (owner and owner.path.."_" or "") .. n.name
        n.index = #tree.nodes
        n.caption = (owner and owner.caption.." / " or "") .. n.name
        if not owner then tree.groups[#tree.groups+1]={node=n,name=n.name} end
        if not visit(l,n) then tree.leaves[#tree.leaves+1]={node=n,name=n.path} end
        -- Reverse this postorder list to match Aseprite's top-to-bottom timeline.
        tree.choices[#tree.choices+1] = n
      elseif not blocked then
        layerCounts[key]=(layerCounts[key] or 0)+1
        local name=trim(l.name)
        if name=="" then name="Layer_"..i end
        if layerCounts[key]>1 then name=name.."_"..layerCounts[key] end
        n.index=#tree.nodes
        n.caption=(owner and owner.caption.." / " or "")..name
        n.path=(owner and owner.path.."_" or "")..name
      end
    end
    return hasGroups
  end
  visit(sprite,nil)
  for _, sl in ipairs(sprite.slices) do
    local k = lower(trim(sl.name))
    tree.byName[k] = tree.byName[k] and true or sl
    tree.slices[#tree.slices+1] = {name=sl.name,slice=sl}
  end
  return tree
end

local function imageName(name,opt)
  local value=clean(name)
  if opt.compact then return (value:gsub(" +","")) end
  return value
end

local function selectedItems(tree,opt)
  local items,counts={},{}
  for _,idx in ipairs(opt.groupIndices) do
    local n=tree.nodes[idx]
    check(n and n.index and n.layer.isGroup,"The group selection changed. Please reopen the exporter.")
    local key=lower(imageName(n.name,opt))
    counts[key]=(counts[key] or 0)+1
    items[#items+1]={node=n,name=n.name,key=key}
  end
  check(#items>0,"Choose at least one group. Preview groups are excluded.")
  -- Keep ordinary filenames. Add the parent path only for ambiguous names.
  for _,item in ipairs(items) do
    if counts[item.key]>1 then item.name=item.node.path end
  end
  return items
end

local function asSet(indices)
  local set={}
  for _,idx in ipairs(indices) do set[idx]=true end
  return set
end

-- Walk from each paint/tilemap layer up to its nearest requested group.
-- Choosing both a parent and a child must not emit the same layer twice.
local function layerChoices(tree,opt)
  local roots={}
  if opt.mode=="selected" then
    roots=asSet(opt.groupIndices)
  else
    local items=opt.mode=="leaves" and tree.leaves or tree.groups
    for _,item in ipairs(items) do roots[item.node.index]=true end
  end
  local ungrouped=opt.mode=="auto" and #tree.groups==0
  local choices={}
  for _,n in ipairs(tree.nodes) do
    if n.index and not n.layer.isGroup and not (n.helper and opt.helpers) then
      local visible,owner=n.visible,n.parent
      while owner and not roots[owner.index] do
        visible=visible and owner.visible
        owner=owner.parent
      end
      if (owner or ungrouped) and (visible or opt.all or opt.split=="selected") then
        choices[#choices+1]={node=n,index=n.index,owner=owner,
          caption=n.caption..(visible and "" or " [hidden]")}
      end
    end
  end
  return choices
end

local function layerItems(tree,opt)
  local selected=asSet(opt.layerIndices)
  local items,used={},{}
  local choices=layerChoices(tree,opt)
  for i=#choices,1,-1 do
    local c=choices[i]
    if opt.split~="selected" or selected[c.index] then
      -- The full path distinguishes e.g. two Waterline layers in different groups.
      local base=imageName(c.node.path,opt)
      local name,serial=base,2
      while used[lower(name)] do
        name=base.."_"..serial
        serial=serial+1
      end
      used[lower(name)]=true
      items[#items+1]={node=c.node,owner=c.owner,name=name}
    end
  end
  check(#items>0,"No layers to export. Check the selected groups, layer visibility and filters.")
  return items
end

local function targets(tree,opt,base)
  local mode = opt.mode
  if mode=="auto" then mode = #tree.groups>0 and "groups" or "canvas" end
  local items = ({groups=tree.groups,leaves=tree.leaves,slices=tree.slices,canvas={{name=base}}})[mode]
  if opt.split~="merge" then
    check(mode~="slices" and mode~="canvas","Use Auto, Selected groups or Leaf groups to split layers.")
    items=layerItems(tree,opt)
  elseif mode=="selected" then
    items=selectedItems(tree,opt)
  end
  check(items and #items>0, "No matching groups or slices. Try Auto or Merged canvas.")
  for _,item in ipairs(items) do
    -- Split layers inherit the group's slice, never an unrelated layer-name slice.
    local group=item.owner or (item.node and item.node.layer.isGroup and item.node)
    if group then
      item.slice=tree.byName[lower(group.label)]
      check(item.slice~=true,"Multiple slices named "..group.label..". Use unique slice names.")
    end
    if item.slice then
      local b=item.slice.bounds
      check(b and b.x>=0 and b.y>=0 and b.width>0 and b.height>0
        and b.x+b.width<=opt.width and b.y+b.height<=opt.height, "Slice outside canvas: "..item.name)
    end
  end
  return items
end

local function isolate(tree,item,opt)
  local target, path = item.node, {}
  local n = target
  while n do path[n]=true; n=n.parent end
  for _,v in ipairs(tree.nodes) do
    v.inside = not target or v==target or (v.parent and v.parent.inside) or false
    local allowed = not v.blocked and not (v.helper and opt.helpers)
    v.layer.isVisible = allowed and (path[v] or (v.inside and (v.visible or opt.all)))
  end
end

-- Read the source grid before Sprite(source) resets it on some Aseprite versions.
local boundIds={"none","grid","pixels"}
local bounds={"Full canvas","Trim to grid","Trim to pixels"}

local function cropMode(value)
  if not value or value=="0" then return "none" end
  if value=="1" then return "pixels" end
  indexOf(boundIds,value)
  return value
end

-- Snap the outer edges of the shared, nonempty rectangle. Its far edges
-- are exclusive, so a drawing ending on a grid line adds no extra cell.
local function cropBounds(r,opt)
  if not r or opt.crop~="grid" then return r end
  local g=opt.grid
  local function span(first,size,origin,step)
    local a=(first-origin)//step
    local b=(first+size-1-origin)//step
    return origin+a*step,(b-a+1)*step
  end
  local x,w=span(r.x,r.width,g.x,g.width)
  local y,h=span(r.y,r.height,g.y,g.height)
  check(w<=32767 and h<=32767 and w*h<=96000000,"Grid-aligned image too large. Check the sprite grid size.")
  return Rectangle(x,y,w,h)
end

local function render(s, frame, rect)
  -- A shifted grid can straddle the canvas. Pad with transparency rather
  -- than revealing pixels in cels extending beyond the canvas.
  if rect.x<0 or rect.y<0 or rect.x+rect.width>s.width or rect.y+rect.height>s.height then
    local clip=rect:intersect(Rectangle(0,0,s.width,s.height))
    local visible=render(s,frame,clip)
    return Image(visible,Rectangle(rect.x-clip.x,rect.y-clip.y,rect.width,rect.height))
  end
  local im = Image(rect.width,rect.height,ColorMode.RGB)
  im:drawSprite(s,frame,Point(-rect.x,-rect.y))
  return im
end

local function output(s,opt)
  local result = {files={},ignored={},index={source=fs.fileName(s.filename),version=1,
    canvas={width=s.width,height=s.height},assets={}}}
  local paths, estimated = {}, 0
  local function queue(name,image)
    local k = lower(name)
    check(not paths[k], "Duplicate output: "..name..". Change the duplicate name. No files were written.")
    paths[k]=true
    estimated=estimated+image.width*image.height
    check(estimated<=96000000,"Output is too large. Trim the edges or export selected groups separately.")
    result.files[#result.files+1]={name=name,image=image}
  end
  return result,queue
end

local function asset(item,r,stem)
  local info={name=stem,width=r.width,height=r.height,sourceX=r.x,sourceY=r.y,frames={}}
  if item.node and not item.node.layer.isGroup then info.layerPath=item.node.caption end
  if item.slice and item.slice.pivot then
    info.pivot={x=item.slice.pivot.x,y=item.slice.pivot.y}
  end
  return info
end

-- Refer to groups by position so the same selection works on a sprite copy.
local function initialGroups(tree)
  local rows=ui and app.range and app.range.layers
  if rows and #rows>1 then
    local result={}
    for i=#tree.choices,1,-1 do
      local n=tree.choices[i]
      for _,row in ipairs(rows) do
        if row==n.layer then result[#result+1]=n.index; break end
      end
    end
    if #result>0 then return result end
  end
  for _,node in ipairs(tree.nodes) do
    if node.layer==app.layer and not node.blocked then
      return {node.layer.isGroup and node.index or (node.parent and node.parent.index)}
    end
  end
  return {}
end

local function initialLayers(tree)
  local rows=app.range and app.range.layers
  local result={}
  for i=#tree.nodes,1,-1 do
    local n=tree.nodes[i]
    if n.index and not n.layer.isGroup then
      if rows and #rows>1 then
        for _,row in ipairs(rows) do
          if row==n.layer then result[#result+1]=n.index; break end
        end
      elseif n.layer==app.layer then
        result[#result+1]=n.index
      end
    end
  end
  return result
end

local function choose(kind,choices,indices,topLevel)
  local picker=Dialog{title="Choose "..kind}
  local checked,used=asSet(indices),{}
  local function field(n) return (kind=="groups" and "group_" or "layer_")..n.index end
  local function selectSet(which)
    local values={}
    for _,n in ipairs(choices) do
      values[field(n)]=which=="all" or (which=="top" and not n.parent)
    end
    picker.data=values
  end
  picker:button{text="All",onclick=function() selectSet("all") end}
        :button{text="None",onclick=function() selectSet("none") end}
  if topLevel then
    picker:button{text="Top level",onclick=function() selectSet("top") end}
  end
  for i=#choices,1,-1 do
    local n=choices[i]
    local label=n.caption
    local suffix=2
    while used[label] do
      label=n.caption.." ["..suffix.."]"
      suffix=suffix+1
    end
    used[label]=true
    picker:newrow():check{id=field(n),text=label,selected=checked[n.index] or false}
  end
  picker:newrow():button{id="apply",text="OK",focus=true}
        :button{id="cancel",text="Cancel"}
        :show{autoscrollbars=true}
  local v=picker.data
  if not v.apply then return indices end
  local result={}
  for i=#choices,1,-1 do
    local n=choices[i]
    if v[field(n)] then result[#result+1]=n.index end
  end
  return result
end

-- Ancestors disambiguate repeated tags such as Forward/idle and Right/idle.
local function tagList(s, containers)
  local tags, result = {}, {}
  for _, t in ipairs(s.tags) do
    tags[#tags+1] = {label=trim(t.name), first=t.fromFrame.frameNumber, last=t.toFrame.frameNumber,
      dir=t.aniDir, repeats=t.repeats or 0}
  end
  local function encloses(a,b)
    return a.first <= b.first and a.last >= b.last and (a.first < b.first or a.last > b.last)
  end
  for _, t in ipairs(tags) do
    local parents, leaf = {}, true
    for _, u in ipairs(tags) do
      if encloses(u,t) then parents[#parents+1] = u end
      if encloses(t,u) then leaf = false end
    end
    table.sort(parents,function(a,b) return a.last-a.first > b.last-b.first end)
    local parts = {}
    for _, p in ipairs(parents) do parts[#parts+1] = p.label end
    parts[#parts+1] = t.label
    t.path = table.concat(parts,"_")
    t.caption=table.concat(parts," / ").."  ["..t.first.."-"..t.last.."]"
    t.leaf = leaf
    if leaf or containers then
      t.id=#result+1
      result[t.id]=t
    end
  end
  return result
end

-- Tag IDs belong to the source document. A group ID is the same stable
-- layer-tree position used by both pickers. Zero represents a whole canvas.
local function tagGroups(tree,opt)
  local result,seen={},{}
  local function add(n)
    local id=n and n.index or 0
    if not seen[id] then
      seen[id]=true
      result[#result+1]={id=id,caption=n and n.caption or "Canvas"}
    end
  end
  if opt.split=="selected" then
    local selected=asSet(opt.layerIndices)
    local choices=layerChoices(tree,opt)
    for i=#choices,1,-1 do
      if selected[choices[i].index] then add(choices[i].owner) end
    end
  elseif opt.mode=="selected" then
    for _,id in ipairs(opt.groupIndices) do add(tree.nodes[id]) end
  elseif opt.mode=="leaves" then
    for i=#tree.leaves,1,-1 do add(tree.leaves[i].node) end
  elseif opt.mode=="auto" and #tree.groups>0 then
    for i=#tree.groups,1,-1 do add(tree.groups[i].node) end
  else
    add(nil)
  end
  return result
end

local function tagSummary(groups,opt)
  local total,owners=0,0
  for _,g in ipairs(groups) do
    local assignment=opt.tagsByGroup[g.id] or {}
    local count=0
    for _,t in ipairs(opt.catalog) do
      if assignment[t.id] then count=count+1 end
    end
    total=total+count
    if count>0 then owners=owners+1 end
  end
  local summary=total.." tags"
  if #groups>1 then summary=total.." clips, "..owners.."/"..#groups.." groups" end
  return "Choose tags...  ("..summary..")",total>0
end

-- Edits stay local until OK. The shared view ticks only tags common to all.
-- Toggling one tag there leaves the other per-group choices intact.
local function chooseTags(groups,opt)
  if #groups==0 then return end
  local p=Dialog{title="Choose tags"}
  local labels={"All selected groups"}
  local target,working={},{}
  for i,g in ipairs(groups) do
    local label=i..". "..g.caption
    labels[#labels+1]=label
    target[label]=g.id
    working[g.id]={}
    for tag,on in pairs(opt.tagsByGroup[g.id] or {}) do working[g.id][tag]=on end
  end
  local function field(t) return "tag_"..t.id end
  local current=nil
  local function state(t)
    if current then return working[current][t.id]==true end
    for _,g in ipairs(groups) do
      if not working[g.id][t.id] then return false end
    end
    return true
  end
  local function setTag(t,on)
    for _,g in ipairs(groups) do
      if not current or current==g.id then working[g.id][t.id]=on end
    end
  end
  local function refresh()
    local values={}
    for _,t in ipairs(opt.catalog) do values[field(t)]=state(t) end
    p.data=values
  end
  local function setAll(on,leafOnly)
    for _,t in ipairs(opt.catalog) do setTag(t,on and (not leafOnly or t.leaf)) end
    refresh()
  end
  if #groups>1 then
    p:combobox{id="applyTo",label="Apply to",options=labels,option=labels[1],onchange=function()
        local id=target[p.data.applyTo]
        if id~=current then current=id;refresh() end
      end}
     :newrow():label{text="All groups shows only shared checks. Choose a group for its own tags."}
  end
  p:newrow():button{text="All",onclick=function() setAll(true,false) end}
   :button{text="Leaf tags",onclick=function() setAll(true,true) end}
   :button{text="None",onclick=function() setAll(false,false) end}
  for _,t in ipairs(opt.catalog) do
    local id=field(t)
    p:newrow():check{id=id,text=t.caption..(t.leaf and "" or "  (parent)"),selected=state(t),
      onclick=function() setTag(t,p.data[id]) end}
  end
  p:newrow():button{id="apply",text="OK",focus=true}
   :button{id="cancel",text="Cancel"}
   :show{autoscrollbars=true}
  if p.data.apply then
    for _,g in ipairs(groups) do opt.tagsByGroup[g.id]=working[g.id] end
  end
end

local function options(source,tree,preview)
  local base=fs.filePath(source.filename)
  local dest=params.out or (base~="" and fs.joinPath(base,"Export",clean(fs.fileTitle(source.filename)),"Animation") or "")
  local opt={dir=dest,mode=params.mode or "auto",split=params.split or "merge",
    crop=cropMode(params.trim),
    all=params.all=="1",compact=params.compact=="1",
    helpers=params.helpers~="0",meta=params.meta~="0",preview=params.preview=="1",
    groupIndices=initialGroups(tree),layerIndices=initialLayers(tree),
    catalog=tagList(source,true),tagsByGroup={},
    cols=tonumber(params.cols or "0"),format=params.format or "sheet",range=params.range or "leaf"}
  indexOf(splitIds,opt.split)
  local grid=source.gridBounds
  if not ui then
    opt.grid={x=grid.x,y=grid.y,width=tonumber(params.gridWidth or grid.width),
      height=tonumber(params.gridHeight or grid.height)}
    return opt
  end
  local d=Dialog{title=title}
  local function updateGrid()
    local v=d.data
    local enabled=opt.mode~="slices" and v.crop==bounds[2]
    for _,id in ipairs({"gridWidth","gridHeight","resetGrid"}) do
      d:modify{id=id,enabled=enabled}
    end
  end
  local animations=#opt.catalog>0 and ranges or {ranges[1],ranges[2],ranges[3]}
  local function buttonText(kind,indices,choices)
    if #choices==0 then return "No eligible "..kind end
    local names={}
    for _,idx in ipairs(indices) do names[#names+1]=tree.nodes[idx].caption end
    local summary=table.concat(names,", ")
    if summary=="" or #summary>25 then summary=#names.." of "..#choices.." selected" end
    return "Choose "..kind.."...  ("..summary..")"
  end
  local function readScope(v)
    opt.mode=scopeIds[indexOf(scopes,v.scope)]
    opt.split=splitIds[indexOf(splits,v.split)]
    opt.all=v.all
    opt.range=rangeIds[indexOf(ranges,v.range)]
    if tree.helpers then opt.helpers=v.helpers end
  end
  local function updateSelection()
    readScope(d.data)
    local groups=opt.mode=="selected"
    local canSplit=opt.mode~="canvas" and opt.mode~="slices"
    if not canSplit and opt.split~="merge" then
      d.data={split=splits[1]}
      opt.split="merge"
    end
    local manual=opt.split=="selected"
    local ready=not groups or #opt.groupIndices>0
    local choices=manual and layerChoices(tree,opt) or {}
    if manual then
      local allowed={}
      for _,c in ipairs(choices) do allowed[c.index]=true end
      local kept={}
      for _,idx in ipairs(opt.layerIndices) do
        if allowed[idx] then kept[#kept+1]=idx end
      end
      opt.layerIndices=kept
      ready=ready and #kept>0
    end
    d:modify{id="groups",enabled=groups and #tree.choices>0,
      text=buttonText("groups",opt.groupIndices,tree.choices)}
    d:modify{id="split",enabled=canSplit}
    d:modify{id="crop",enabled=opt.mode~="slices"}
    updateGrid()
    d:modify{id="layers",enabled=manual and #choices>0,
      text=manual and buttonText("layers",opt.layerIndices,choices) or "Choose layers..."}
    d:modify{id="all",enabled=not manual}
    local filter=opt.range=="selected"
    local tagText,enabled="Choose tags...",false
    if filter then
      local groupsForTags=tagGroups(tree,opt)
      local hasSelection
      tagText,hasSelection=tagSummary(groupsForTags,opt)
      enabled=ready and #groupsForTags>0
      ready=enabled and hasSelection
    end
    d:modify{id="tags",enabled=enabled,text=tagText}
    d:modify{id="export",enabled=ready}
    d:modify{id="preview",enabled=ready}
  end
  local function readDialog(isPreview)
    local v=d.data
    readScope(v)
    opt.dir,opt.crop=trim(v.dir),boundIds[indexOf(bounds,v.crop)]
    opt.grid={x=grid.x,y=grid.y,width=v.gridWidth,height=v.gridHeight}
    opt.meta,opt.preview,opt.compact=v.meta,isPreview,v.compact
    opt.cols=v.cols
    opt.format=formatIds[indexOf(formats,v.format)]
    return opt
  end
  d:combobox{id="scope",label="Source",options=scopes,option=scopes[1],onchange=updateSelection}
   :newrow():button{id="groups",label="Groups",text=buttonText("groups",opt.groupIndices,tree.choices),
     enabled=false,onclick=function()
       opt.groupIndices=choose("groups",tree.choices,opt.groupIndices,#tree.groups<#tree.choices)
       updateSelection()
     end}
   :newrow():combobox{id="split",label="Export mode",options=splits,option=splits[1],onchange=updateSelection}
   :newrow():button{id="layers",label="Layers",text="Choose layers...",enabled=false,onclick=function()
       readScope(d.data)
       opt.layerIndices=choose("layers",layerChoices(tree,opt),opt.layerIndices)
       updateSelection()
     end}
   :newrow():combobox{id="range",label="Animation",options=animations,option=ranges[1],onchange=updateSelection}
   :newrow():button{id="tags",label="Tags",text="Choose tags...",enabled=false,onclick=function()
      readScope(d.data)
      chooseTags(tagGroups(tree,opt),opt)
      updateSelection()
    end}
   :newrow():combobox{id="format",label="Output",options=formats,option=formats[1]}
   :number{id="cols",label="Columns",text="0",decimals=0}
   :label{text="0 = Auto (up to 8)"}
   :newrow():combobox{id="crop",label="Bounds",options=bounds,option=bounds[indexOf(boundIds,opt.crop)],onchange=updateGrid}
   :newrow():number{id="gridWidth",label="Grid size",text=tostring(grid.width),decimals=0,enabled=opt.crop=="grid"}
   :label{text="x"}
   :number{id="gridHeight",text=tostring(grid.height),decimals=0,enabled=opt.crop=="grid"}
   :label{text="px"}
   :button{id="resetGrid",text="Use sprite grid",enabled=opt.crop=="grid",onclick=function()
      d.data={gridWidth=grid.width,gridHeight=grid.height}
    end}
  if grid.x~=0 or grid.y~=0 then
    d:newrow():label{text=string.format("Grid origin: %d, %d px",grid.x,grid.y)}
  end
  d:newrow():check{id="all",label="Visibility",text="Include hidden layers inside groups",selected=false}
  if tree.helpers then
    d:newrow():check{id="helpers",text="Skip Reference and Guides layers",selected=true,onclick=updateSelection}
  end
  d:newrow():check{id="compact",label="File names",text="Remove spaces",selected=false}
   :newrow():check{id="meta",label="Metadata",text="Write index.json",selected=true}
   :entry{id="dir",label="Folder",text=dest}
   :newrow():label{text="Preview groups are excluded. Matching slices keep their bounds."}
   :newrow():button{id="export",text="Export",focus=true}
   :button{id="preview",text="Preview list",onclick=function()
      local ok,err=pcall(function() preview(readDialog(true)) end)
      if not ok then app.alert{title="Preview failed",text=tostring(err)} end
    end}
   :button{id="cancel",text="Cancel"}
   :show{autoscrollbars=true}
  if not d.data.export then return end
  return readDialog(false)
end

-- Trimming a layer independently would make the pieces drift when overlaid.
-- Use the union of the selected layers and all exported frames for each group.
local function trimLayers(s,tree,items,opt,jobs)
  if opt.crop=="none" or opt.split=="merge" then return end
  local full=Rectangle(0,0,s.width,s.height)
  local areas,frameSets={},{}
  for _,item in ipairs(items) do
    if not item.slice then
      isolate(tree,item,opt)
      local group=item.owner or tree
      local list=item.jobs or jobs
      if not frameSets[list] then
        local frames={}
        for _,job in ipairs(list) do
          for _,i in ipairs(job.order) do frames[i]=true end
        end
        frameSets[list]=frames
      end
      for i in pairs(frameSets[list]) do
        local b=render(s,i,full):shrinkBounds()
        if b.width>0 and b.height>0 then
          areas[group]=areas[group] and areas[group]:union(b) or b
        end
      end
    end
  end
  for _,item in ipairs(items) do item.bounds=cropBounds(areas[item.owner or tree],opt) end
end

local function frames(t)
  local rev = t.dir == AniDir.REVERSE or t.dir == AniDir.PING_PONG_REVERSE
  local ping = t.dir == AniDir.PING_PONG or t.dir == AniDir.PING_PONG_REVERSE
  local list = {}
  for i=t.first,t.last do list[#list+1] = rev and t.last-(i-t.first) or i end
  -- One cycle with no repeated endpoints. Finite repeat counts stay in the index.
  if ping and t.repeats ~= 1 then
    for i=#list-1,2,-1 do list[#list+1] = list[i] end
  end
  return list, ping and (rev and "pingpong_reverse" or "pingpong") or (rev and "reverse" or "forward")
end

local function clips(s,opt)
  local tags = opt.range=="selected" and opt.catalog or
    (opt.range~="timeline" and tagList(s,opt.range=="all") or {})
  if opt.range=="selected" then check(#tags>0,"This sprite has no animation tags.") end
  if #tags==0 then tags={{first=1,last=#s.frames,dir=AniDir.FORWARD,repeats=0}} end
  local jobs,used={},{}
  for _,t in ipairs(tags) do
    local order,dir=frames(t)
    local suffix=t.path
    if suffix then
      local n=2
      while used[lower(suffix)] do suffix=t.path.."_"..n; n=n+1 end
      used[lower(suffix)]=true
    end
    jobs[#jobs+1]={id=t.id,order=order,tag=t.path,suffix=suffix,direction=dir,repeats=t.repeats}
  end
  return jobs
end

-- One chosen group can own several individual layers. All those layers must
-- use the same clips and crop bounds, even when another group uses other tags.
local function assignClips(items,opt,jobs)
  if opt.range~="selected" then return items end
  local chosen,byOwner={},{}
  for _,item in ipairs(items) do
    local owner=item.owner or (item.node and item.node.layer.isGroup and item.node)
    local id=owner and owner.index or 0
    if not byOwner[id] then
      local enabled=opt.tagsByGroup[id] or {}
      local list={}
      for _,job in ipairs(jobs) do
        if enabled[job.id] then list[#list+1]=job end
      end
      byOwner[id]=list
    end
    item.jobs=byOwner[id]
    if #item.jobs>0 then chosen[#chosen+1]=item end
  end
  check(#chosen>0,"Choose at least one tag for the current groups.")
  return chosen
end

-- Keep a common origin for every tag and every frame of one group.
local function region(s,item,opt,jobs)
  if item.slice then return item.slice.bounds end
  local full=Rectangle(0,0,s.width,s.height)
  if opt.crop=="none" then return full end
  if opt.split~="merge" then return item.bounds end
  local area,seen=nil,{}
  for _,job in ipairs(jobs) do
    for _,i in ipairs(job.order) do
      if not seen[i] then
        local b=render(s,i,full):shrinkBounds()
        if b.width>0 and b.height>0 then area=area and area:union(b) or b end
        seen[i]=true
      end
    end
  end
  return cropBounds(area,opt)
end

local function compile(s,opt,base)
  local tree=scan(s)
  local items=targets(tree,opt,base)
  local jobs=clips(s,opt)
  items=assignClips(items,opt,jobs)
  trimLayers(s,tree,items,opt,jobs)
  local result,queue=output(s,opt)
  local shared=opt.mode=="slices" and s.width*s.height*#s.frames<=20000000
  local cache={}
  for idx,item in ipairs(items) do
    if idx==1 or item.node then isolate(tree,item,opt) end
    local itemJobs=item.jobs or jobs
    local r=region(s,item,opt,itemJobs)
    local function read(i)
      if not shared then return render(s,i,r) end
      if not cache[i] then cache[i]=render(s,i,Rectangle(0,0,s.width,s.height)) end
      return Image(cache[i],r)
    end
    for _,job in ipairs(itemJobs) do
      local stem=imageName(item.name,opt)
      if job.tag and (#jobs>1 or (not item.node and not item.slice)) then
        stem=stem.."_"..imageName(job.suffix,opt)
      end
      local list=job.order
      local visible=false
      if r then
        for _,i in ipairs(list) do
          if not read(i):isEmpty() then visible=true; break end
        end
      end
      if not visible then
        result.ignored[#result.ignored+1]=stem
      else
        local count,w,h=#list,r.width,r.height
        local cols=math.min(count,opt.cols==0 and 8 or opt.cols)
        local rows=(count+cols-1)//cols
        local info=asset(item,r,stem)
        info.tag,info.direction,info.repeats,info.frameCount=job.tag,job.direction,job.repeats,count
        local sheet
        if opt.format~="frames" then
          check(w*cols<=32767 and h*rows<=32767 and w*h*cols*rows<=64000000,
            stem.." is too large. Adjust columns, trim bounds or export individual frames.")
          info.sheet,info.columns,info.rows=stem..".png",cols,rows
          sheet=Image(w*cols,h*rows,ColorMode.RGB)
          queue(info.sheet,sheet)
        end
        for k,i in ipairs(list) do
          local im=read(i)
          local f={sourceFrame=i,durationMs=math.floor(s.frames[i].duration*1000+0.5)}
          if sheet then
            f.x,f.y=(k-1)%cols*w,(k-1)//cols*h
            sheet:drawImage(im,Point(f.x,f.y))
          end
          if opt.format~="sheet" then
            f.file=stem..string.format("_%03d.png",k)
            queue(f.file,im)
          end
          info.frames[k]=f
        end
        table.insert(result.index.assets,info)
      end
    end
  end
  return result
end

local function publish(result,opt)
  check(#result.files>0,"Nothing to export. Check the frame, layer visibility and slice bounds.")
  if opt.meta then
    result.files[#result.files+1]={name="index.json",data=json.encode(result.index).."\n"}
  end
  local existing,lines={},{}
  for _,entry in ipairs(result.files) do
    entry.path=fs.joinPath(opt.dir,entry.name)
    check(not fs.isDirectory(entry.path),"This name belongs to a folder: "..entry.name)
    if fs.isFile(entry.path) then existing[#existing+1]=entry.name end
    local info=entry.name
    if entry.image then info=info.."   "..entry.image.width.." x "..entry.image.height end
    if #lines<10 then lines[#lines+1]=info end
    if not ui then print(info) end
  end
  if #result.files>#lines then lines[#lines+1]="... and "..(#result.files-#lines).." more files" end
  local summary="Assets: "..#result.index.assets.."    Files: "..#result.files.."    Empty: "..#result.ignored
  if opt.preview then
    lines[#lines+1]=summary.."    Existing: "..#existing
    lines[#lines+1]=opt.dir
    if ui then app.alert{title="Preview - no files written",text=lines}
    else print("PREVIEW",summary) end
    return
  end
  if #existing>0 and (ui or params.overwrite~="1") then
    check(ui,"File already exists: "..existing[1]..". To replace, use --script-param overwrite=1")
    local note={"Replace "..#existing.." existing file(s) in this folder?",opt.dir}
    for i=1,math.min(6,#existing) do note[#note+1]=existing[i] end
    if app.alert{title=title,text=note,buttons={"Replace","Cancel"}}~=1 then return end
  end
  if not fs.isDirectory(opt.dir) then fs.makeAllDirectories(opt.dir) end
  check(fs.isDirectory(opt.dir),"Cannot create folder: "..opt.dir)
  for _,e in ipairs(result.files) do
    if e.image then check(e.image:saveAs(e.path),"Could not save: "..e.path)
    else
      local f,err=io.open(e.path,"wb")
      check(f,"Could not open index.json: "..tostring(err))
      local written=f:write(e.data)
      local closed=f:close()
      check(written and closed,"Could not finish writing: "..e.path)
    end
  end
  if ui then
    local message={summary,opt.dir}
    if #result.ignored>0 then message[#message+1]="Skipped empty: "..table.concat(result.ignored,", ",1,math.min(4,#result.ignored)) end
    app.alert{title="Export complete",text=message}
  else print("OK",summary,opt.dir) end
end

-- Some Aseprite 1.3 builds remap the tile IDs of a multi-tileset sprite
-- during duplication. Restore the original IDs (including flip flags) on the copy.
local function syncTileIds(src, dst)
  for i, layer in ipairs(src.layers) do
    local clone = dst.layers[i]
    if layer.isGroup then
      syncTileIds(layer,clone)
    elseif layer.isTilemap then
      for _, cel in ipairs(layer.cels) do
        local im = clone:cel(cel.frameNumber).image
        local bytes = cel.image.bytes
        if im.bytes ~= bytes then im.bytes = bytes end
      end
    end
  end
end

local function export(source,opt)
  indexOf(formatIds,opt.format)
  indexOf(rangeIds,opt.range)
  check(opt.cols and opt.cols>=0 and opt.cols%1==0,"Columns must be zero or a positive integer.")
  if opt.crop=="grid" and opt.mode~="slices" then
    local w,h=opt.grid.width,opt.grid.height
    check(w and h and w>=1 and h>=1 and w<=32767 and h<=32767 and w%1==0 and h%1==0,
      "Grid width and height must be whole numbers from 1 to 32767.")
  end
  opt.width,opt.height=source.width,source.height
  check(opt.dir:match("^%a:[/\\]") or opt.dir:match("^[/\\]"), "Save the sprite first or enter an absolute output folder.")
  opt.dir = fs.normalizePath(opt.dir)
  local layer, frame = app.layer, app.frame.frameNumber
  local base = fs.fileTitle(source.filename)
  -- Only edit visibility on a duplicate, including when the original has unsaved changes.
  local copy = Sprite(source)
  local ok, result = pcall(function()
    if #source.tilesets > 0 then syncTileIds(source,copy) end
    return compile(copy,opt,base)
  end)
  copy:close()
  if app.sprite ~= source then app.sprite = source end
  if layer and app.layer ~= layer then app.layer = layer end
  if app.frame.frameNumber ~= frame then app.frame = frame end
  if not ok then error(result,0) end
  publish(result,opt)
end

local function main()
  local source = app.sprite
  check(source,"Please open a sprite first.")
  local opt = options(source,scan(source),function(v) export(source,v) end)
  if opt then export(source,opt) end
end

local ok, err = pcall(main)
if not ok then
  if ui then app.alert{title="Export failed",text=tostring(err)}
  else error(err,0) end
end
