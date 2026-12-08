-- Measurement mode (owner acceptance, 2026-09-24; never deployed): give game threads the
-- release-build debug hook. The harness keeps a DAP socket open, so ResolveThreadDebugHook
-- would pick DebuggerSetHook (call/return/line hook) for every thread; the release game has
-- no debugger socket and resolves to SetInfiniteLoopDetectionHook. Only the debugger branch
-- is skipped. The engine's new-game Lua reload re-defines ResolveThreadDebugHook, so a
-- real-time watchdog (threads survive the reload) reinstalls it and logs every reinstall.
local state=rawget(_G,'RELEASE_HOOKS_STATE') or {reinstalls={}}
rawset(_G,'RELEASE_HOOKS_STATE',state)
local function release_resolve()
  if next(SuspendDebugHookReasons) then return end
  local SetBacktraceHook=rawget(_G,'SetBacktraceHook')
  if SetBacktraceHook and (config.HeatmapProfile or config.FunctionProfiler) then return SetBacktraceHook end
  if SetBacktraceHook and config.Backtrace then return SetBacktraceHook end
  local loop=not Platform.ged and rawget(_G,'SetInfiniteLoopDetectionHook')
  if loop then return loop end
end
local function install(reason)
  rawset(_G,'ResolveThreadDebugHook',release_resolve)
  UpdateThreadDebugHook()
  state.reinstalls[#state.reinstalls+1]={ticks=GetPreciseTicks(),reason=reason}
end
install('initial')
rawset(_G,'RELEASE_HOOKS_ACTIVE',tostring(GetThreadDebugHook()==rawget(_G,'SetInfiniteLoopDetectionHook')))
if not state.watchdog then
  state.watchdog=true
  CreateRealTimeThread(function()
    while true do
      state.beats=(state.beats or 0)+1
      if rawget(_G,'ResolveThreadDebugHook')~=release_resolve
        or GetThreadDebugHook()~=(release_resolve() or false) then install('restored after engine change') end
      Sleep(20)
    end
  end)
end
