-- Measurement mode (owner, 2026-09-24; never deployed): make the debug build's PrefabMarkers
-- registry answer the names the release game resolves. Debug registry keys carry a POI prefix
-- ("Playable.Dark.FlatMid23") while placed PrefabMarker objects compose "Dark.FlatMid23", so the
-- decor top-up resolved ~190 markers in the harness against 1927 in release Mars.exe at 61N136W.
-- A miss falls back to the unique POI-prefixed entry with the same type and name. Ambiguous names
-- stay unresolved and are counted. Direct hits, pairs() and # are unchanged. The registry is
-- rebuilt on DataLoaded, so a real-time watchdog reinstalls on a new registry and logs it.
local state=rawget(_G,'RELEASE_PREFAB_NAMES_STATE') or {installs={},hits=0,ambiguous_misses=0}
rawset(_G,'RELEASE_PREFAB_NAMES_STATE',state)
local function install(registry,reason)
  local alias,ambiguous,aliases,ambiguous_count={}, {},0,0
  for key,value in pairs(registry) do
    if type(key)=='string' and type(value)=='table' then
      local rest=key:match('^[^%.]+%.([^%.]+%.[^%.]+)$')
      if rest and rawget(registry,rest)==nil and not ambiguous[rest] then
        if alias[rest]==nil then alias[rest]=value
        elseif alias[rest]~=value then alias[rest]=nil;ambiguous[rest]=true end
      end
    end
  end
  for _ in pairs(alias) do aliases=aliases+1 end
  for _ in pairs(ambiguous) do ambiguous_count=ambiguous_count+1 end
  setmetatable(registry,{__index=function(_,key)
    local value=alias[key]
    if value then state.hits=state.hits+1 elseif ambiguous[key] then state.ambiguous_misses=state.ambiguous_misses+1 end
    return value
  end})
  state.registry=registry
  state.aliases,state.ambiguous=aliases,ambiguous_count
  state.installs[#state.installs+1]={ticks=GetPreciseTicks(),reason=reason,aliases=aliases,ambiguous=ambiguous_count}
end
local function current() local r=rawget(_G,'PrefabMarkers');return type(r)=='table' and r or nil end
local registry=current()
if registry then install(registry,'initial') end
rawset(_G,'RELEASE_PREFAB_NAMES_ACTIVE',tostring(registry~=nil and getmetatable(registry)~=nil and (state.aliases or 0)>0))
if not state.watchdog then
  state.watchdog=true
  CreateRealTimeThread(function()
    while true do
      state.beats=(state.beats or 0)+1
      local r=current()
      if r and (r~=state.registry or getmetatable(r)==nil) then install(r,'new registry') end
      Sleep(20)
    end
  end)
end
