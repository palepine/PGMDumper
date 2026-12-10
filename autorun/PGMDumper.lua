--[[
  PGMDumper — Cheat Engine runtime dumper for Pixel Game Maker MV
  Copyright (C) 2026 palepine

  This program is free software: you can redistribute it and/or modify it under
  the terms of the GNU General Public License as published by the Free Software
  Foundation, either version 3 of the License, or (at your option) any later version.

  This program is distributed in the hope that it will be useful, but WITHOUT
  ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS
  FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.
]]

-- ///---///--///---///--///---///--///--///---///--///---///--///---///--///--///--///--///--///--///--///--///--///--/// GLOBALS & STATE

local PGM =
{
  API = {},
  State = {},
  Helpers = {},
  Lifecycle = {},
  Symbols = {},
  Reflection = {},
  Watches = {},
  Values = {},
  Structures = {},
  Dumps = {},
  GUI = {},
  Portable = {},
  Runtime = {}
}

local CE_VERSION_SUPPORTED = 7.7
local CE_DIRECTORY = getCheatEngineDir() or ''
local SCRIPT_DIRECTORY = CE_DIRECTORY .. [[autorun\]]
local MODULE_DIRECTORY = SCRIPT_DIRECTORY .. [[PGMDumperModules\]]
local PORTABLE_FILES =
{
  { name = 'PGMDumper', path = [[autorun\PGMDumper.lua]] },
  { name = 'PGMDumper.PGMRuntime', path = [[autorun\PGMDumperModules\PGMRuntime.lua]] }
}

local shared = package.loaded[ 'PGMDumper.resources' ]

if type(shared) ~= 'table' then
  shared = {}
  package.loaded[ 'PGMDumper.resources' ] = shared
end

shared.symbols = shared.symbols or {}
shared.watches = shared.watches or {}
shared.watchRefreshLock = shared.watchRefreshLock or createCriticalSection()

-- retire a previous resolver before this reload replaces its closures.
if shared.watchResolverThread then

  pcall( function() shared.watchResolverThread.terminate() end )

  if shared.watchResolverWake then pcall( function() shared.watchResolverWake.setEvent() end ) end

  local waited, finished = pcall( function() return shared.watchResolverThread.waitfor(6000) end )

  if waited and finished then pcall( function() shared.watchResolverThread.destroy() end ) end

  shared.watchResolverThread = nil
end

if shared.watchResolverWake then
  pcall( function() shared.watchResolverWake.destroy() end )
  shared.watchResolverWake = nil
end

if shared.watchSchemaVersion ~= 3 then
  shared.watches = {}
  shared.watchSchemaVersion = 3
end

function printTable(value, indent, visited)
  indent = indent or 0

  visited = visited or {}

  if type(value) ~= 'table' then
    print( string.rep('  ', indent) .. tostring(value) )
    return
  end

  if visited[value] then
    print( string.rep('  ', indent) .. '<cycle>' )
    return
  end

  visited[value] = true

  for key, item in pairs(value) do

    local prefix = string.rep( '  ', indent ) .. tostring(key) .. ' = '

    if type(item) == 'table' then
      print(prefix .. '{')
      printTable( item, indent + 1, visited )
      print( string.rep('  ', indent) .. '}' )
    else
      print( prefix .. tostring(item) )
    end

  end

end

function PGM.Helpers.onMainThread(callback, ...)
  if inMainThread() then return callback(...) end

  return synchronize(callback, ...)
end

function PGM.Lifecycle.log(message)
  PGM.State.log = (PGM.State.log or '') .. tostring(message) .. '\r\n'

  if type(PGM.State.logRuntime) == 'table' then
    PGM.State.logRuntime.log = PGM.State.log
  end

end

--- Validate reflected display name
function PGM.Reflection.isIdentifier(value)
  if type(value) ~= 'string' or value == '' then return false end

  for index = 1, #value do
    local byte = value:byte(index)
    if byte < 0x20 or byte == 0x7F then return false end
  end

  return true
end

function PGM.Reflection.isSymbolName(value)
  return PGM.Reflection.isIdentifier(value)
end

function PGM.Symbols.getAddress(expression)
  local ok, address = getAddress( expression )

  if not ok or type(address) ~= 'number' or address == 0 then return nil end

  return address
end

function PGM.Lifecycle.isUsableProcessId(processId)
  return type(processId) == 'number' and processId > 0 and processId ~= 0xFFFFFFFF and processId ~= 0xFFFFFFFE
end

function PGM.Lifecycle.ensureReady()
  local state = PGM.State.runtime

  if not state or state.status ~= 'ready' then error('PGMDumper is not initialized', 2) end

  if state.processId ~= getOpenedProcessID() then error('PGMDumper belongs to a different process', 2) end

  return state
end

--- Reinterpret address-list records which reference changed symbols
-- CE can otherwise retain the address resolved before a symbol was withdrawn.
-- @param symbols table @ set of changed symbol names
function PGM.Symbols.reinterpretRecords(symbols)
  if not symbols or not next(symbols) then return 0 end

  return PGM.Helpers.onMainThread(
    function()
      local addressList = getAddressList()
      if not addressList then return 0 end

      local reinterpreted = 0

      for index = 0, addressList.getCount() - 1 do
        local record = addressList.getMemoryRecord(index)

        if record and record.Type ~= vtAutoAssembler then
          local expression = tostring( record.getAddress() or '' )
          local referencesChangedSymbol = false

          for symbol in pairs(symbols) do

            if expression:find( symbol, 1, true ) then
              referencesChangedSymbol = true
              break
            end
            
          end

          if referencesChangedSymbol then

            local ok = pcall( function() record.reinterpret() end )

            if ok then reinterpreted = reinterpreted + 1 end
          end

        end

      end

      return reinterpreted
    end
  )
end

function PGM.Symbols.register(name, address)
  if type(address) ~= 'number' or address == 0 then return nil, 'symbol address is invalid' end
  
  local owned = shared.symbols[ name ]
  if owned and owned ~= address then unregisterSymbol( name ) end

  registerSymbol( name, address, true )
  
  shared.symbols[ name ] = address
  return true
end

function PGM.Symbols.unregister(name)
  if shared.symbols[name] then
    unregisterSymbol( name )
  end

  shared.symbols[ name ] = nil
end

function PGM.Symbols.clear()
  local changedSymbols = {}

  for name in pairs(shared.symbols) do

    unregisterSymbol( name )

    changedSymbols[name] = true
  end

  shared.symbols = {}
  PGM.Symbols.reinterpretRecords(changedSymbols)
end

-- ///---///--///---///--///---///--///--///---///--///---///--///---///--///--///--///--///--///--///--///--///--///--/// PORTABILITY

function PGM.Portable.getAttachedSource(attachmentName)
  
  return PGM.Helpers.onMainThread(
    function()
      local tableFile = findTableFile(attachmentName)
      if not tableFile then return nil end

      local stream = createStringStream()
      stream.Position = 0
      tableFile.Stream.Position = 0
      stream.copyFrom( tableFile.Stream, tableFile.Stream.Size )
      local source = stream.DataString
      stream.destroy()
      return source
    end
  )
end

function PGM.Portable.registerModuleResolver(moduleName, fileName, attachmentName)
  package.loaded[ moduleName ] = nil
  package.preload[ moduleName ] = function()
    local source = PGM.Portable.getAttachedSource( attachmentName )

    if source then
      local chunk, parseError = load( source, '@' .. attachmentName )
      if not chunk then error(parseError, 2) end
      return chunk()
    end

    local chunk, loadError = loadfile( MODULE_DIRECTORY .. fileName, 't' )

    if not chunk then error( ('Unable to load %s: %s'):format(moduleName, tostring(loadError)), 2 ) end
    return chunk()
  end

end

function PGM.Portable.readFiles()
  local files = {}

  for _, descriptor in ipairs(PORTABLE_FILES) do

    local path = CE_DIRECTORY .. descriptor.path

    local file, openError = io.open(path, 'rb')
    if not file then return nil, 'Could not read portable dependency ' .. path .. ': ' .. tostring(openError) end
    
    local data = file:read('*a')

    file:close()

    if not data or data == '' then return nil, 'Portable dependency is empty: ' .. path end

    files[ #files + 1 ] =
    {
      name = descriptor.name,
      data = data
    }
  end

  return files
end

function PGM.Portable.replaceTableFile(name, data)
  local existing = findTableFile(name)
  if existing then existing.delete() end

  local tableFile = assert( createTableFile(name), 'Could not create table file ' .. name )
  local stream = createStringStream(data)

  tableFile.Stream.Position = 0
  tableFile.Stream.CopyFrom(stream, 0)
  stream.destroy()
end

function PGM.Portable.attach()
  if not inMainThread() then return PGM.Helpers.onMainThread( PGM.Portable.attach ) end

  local files, readError = PGM.Portable.readFiles()
  if not files then return nil, readError end

  local ok, attachError = pcall(
    function()

      for _, file in ipairs(files) do
        PGM.Portable.replaceTableFile( file.name, file.data )
      end

    end
  )

  if not ok then return nil, 'Could not attach PGMDumper: ' .. tostring(attachError) end
  return true
end

function PGM.API.pgm_attachToTable()
  return PGM.Portable.attach()
end

PGM.Portable.registerModuleResolver( 'PGMDumperModules.PGMRuntime', 'PGMRuntime.lua', 'PGMDumper.PGMRuntime' )

function PGM.Portable.loadRuntime()
  local ok, module = pcall( require, 'PGMDumperModules.PGMRuntime' )
  if ok then return module end

  local chunk, loadError = loadfile( MODULE_DIRECTORY .. 'PGMRuntime.lua', 't' )

  if chunk then
    return chunk()
  end

  error( 'Unable to load PGMDumperModules.PGMRuntime: ' .. tostring(loadError or module) )
end

PGM.Runtime = PGM.Portable.loadRuntime()

-- ///---///--///---///--///---///--///--///---///--///---///--///---///--///--///--///--///--///--///--///--///--///--/// WATCH RESOLVER

function PGM.Reflection.normalizeFields(fields, defaultKind)
  if type(fields) ~= 'table' then
    fields = { fields }
  end

  local result = {}

  for _, field in ipairs(fields) do

    if type(field) == 'table' then

      local selector = field.field or field.name or field.id
      result[ #result + 1 ] =
      {
        selector = selector,
        kind = field.kind or defaultKind or 'variable',
        symbol = field.symbol
      }

    else
      result[ #result + 1 ] =
      {
        selector = field,
        kind = defaultKind or 'variable'
      }

    end

  end

  return result
end

function PGM.Reflection.find(values, selector)

  for _, item in ipairs(values or {}) do

    if selector == item.id or (type(selector) == 'string' and item.name:lower() == selector:lower()) then
      return item
    end

  end

end

function PGM.Watches.resolveCommon(state, watch)
  local desired = {}
  watch.fieldErrors = {}
  watch.resolvedKinds = {}

  local variables, variableError = PGM.Runtime.Project.commonVariables(state)
  local switches, switchError = PGM.Runtime.Project.commonSwitches(state)

  if not variables then return desired, 'common variables unavailable: ' .. tostring(variableError) end
  if not switches then return desired, 'common switches unavailable: ' .. tostring(switchError) end

  local function exact(values, selector)

    for _, item in ipairs(values) do

      if item.name == selector then return item end

    end

  end

  for _, field in ipairs( watch.fields ) do
    local item, fieldError, resolvedKind

    if field.kind == 'auto' then

      local variable = exact( variables, field.selector )
      local switch = exact( switches, field.selector )

      if variable and switch then
        fieldError = 'reflected name exists as both a variable & switch; specify kind explicitly'
      elseif variable then
        item, resolvedKind = variable, 'variable'
      elseif switch then
        item, resolvedKind = switch, 'switch'
      else
        fieldError = 'field absent from reflected common variable and switch storage'
      end
    elseif field.kind == 'variable' then

      item, resolvedKind = exact( variables, field.selector ), 'variable'
    else

      item, resolvedKind = exact( switches, field.selector ), 'switch'
    end

    if item then

      local symbol = field.symbol or (watch.prefix .. '.' .. field.selector)

      desired[symbol] = item.valueAddress
      watch.resolvedKinds[field.selector] = resolvedKind
    else

      watch.fieldErrors[ tostring(field.selector) ] = fieldError or ('reflected common ' .. field.kind .. ' is unavailable')
    end

  end

  if next(watch.fieldErrors) then return desired, 'one/more reflected common fields unavailable' end
  return desired
end

--- Resolve stable ObjectName.FieldName bindings.
-- instance has the requested reflected object name.
function PGM.Watches.resolveObject(state, watch)
  local desired = {}
  watch.instanceId = nil
  watch.instanceAddress = nil
  watch.fieldErrors = {}
  watch.resolvedKinds = {}

  local instances, instanceError = PGM.Runtime.Instances.list(state)
  if not instances then return desired, 'active instance list unavailable: ' .. tostring(instanceError) end

  local matches = {}

  for _, instance in ipairs(instances) do

    if instance.name == watch.objectName then
      matches[ #matches + 1 ] = instance
    end

  end

  if #matches == 0 then return desired, 'object has no active instance' end
  if #matches > 1 then return desired, 'object has multiple active instances' end

  local instance = matches[1]
  local fieldErrors = {}

  for _, field in ipairs(watch.fields) do
    local item, fieldError, resolvedKind

    if field.kind == 'auto' then

      local variable = PGM.Runtime.Instances.findValue( state, instance, field.selector, 'variable' )

      local switch = PGM.Runtime.Instances.findValue( state, instance, field.selector, 'switch' )

      local exactVariable = variable and variable.name == field.selector and variable or nil

      local exactSwitch = switch and switch.name == field.selector and switch or nil

      if exactVariable and exactSwitch then
        fieldError = 'reflected name exists as both a variable & switch; specify kind explicitly'
      elseif exactVariable then
        item, resolvedKind = exactVariable, 'variable'
      elseif exactSwitch then
        item, resolvedKind = exactSwitch, 'switch'
      else
        fieldError = 'field absent from reflected variable and switch storage'
      end
    else
      item, fieldError = PGM.Runtime.Instances.findValue( state, instance, field.selector, field.kind )
      resolvedKind = field.kind
    end

    if item and item.name == field.selector then

      local symbol = field.symbol or (watch.objectName .. '.' .. field.selector)

      desired[symbol] = item.valueAddress
      watch.resolvedKinds[field.selector] = resolvedKind
    elseif item then

      fieldErrors[ tostring(field.selector) ] = 'reflected field name is case-sensitive; actual name is ' .. tostring(item.name)
    else

      fieldErrors[ tostring(field.selector) ] = tostring(fieldError or 'field is absent from reflected storage')
    end

  end

  watch.instanceId = instance.instanceId
  watch.instanceAddress = instance.address
  watch.fieldErrors = fieldErrors

  if next(fieldErrors) then return desired, 'one/more reflected fields unavailable' end
  return desired
end

function PGM.Watches.update(state, watch)

  local desired, resolveError

  if watch.scope == 'common' then
    
    desired, resolveError = PGM.Watches.resolveCommon( state, watch )
  elseif watch.scope == 'object' then

    desired, resolveError = PGM.Watches.resolveObject( state, watch )
  else
    desired, resolveError = {}, 'unknown watch scope: ' .. tostring(watch.scope)
  end

  watch.error = resolveError
  local withdrawn = {}

  for name, oldAddress in pairs(watch.bindings) do

    if desired[name] ~= oldAddress then

      PGM.Symbols.unregister(name)
      watch.bindings[name] = nil
      withdrawn[name] = true
    end

  end

  PGM.Symbols.reinterpretRecords(withdrawn)

  local rebound = {}

  for name, address in pairs(desired) do

    if watch.bindings[name] ~= address then

      local registered = PGM.Symbols.register( name, address )

      if registered then
        watch.bindings[name] = address
        rebound[name] = true
      end

    end

  end

  PGM.Symbols.reinterpretRecords(rebound)
  watch.lastRefresh = os.clock()
end

function PGM.Watches.refreshUnlocked()
  local state = PGM.State.runtime

  if not state or state.status ~= 'ready' or state.processId ~= getOpenedProcessID() then

    local changedSymbols = {}

    for _, watch in pairs(shared.watches) do

      for name in pairs(watch.bindings or {}) do
        PGM.Symbols.unregister(name)
        changedSymbols[name] = true
      end

      watch.bindings = {}
    end

    PGM.Symbols.reinterpretRecords(changedSymbols)

    return
  end

  for _, watch in pairs(shared.watches) do

    local ok, watchError = pcall( PGM.Watches.update, state, watch )
    if not ok then watch.error = tostring(watchError) end

  end

end

--- Serialize worker & manual watch refreshes
function PGM.Watches.refresh()
  local lock = shared.watchRefreshLock

  if not lock.tryEnter() then return nil, 'watch refresh already in progress' end

  local ok, refreshError = pcall( PGM.Watches.refreshUnlocked )
  lock.leave()

  if not ok then error(refreshError, 0) end
  return true
end

--- Stop the background resolver and release its wake event.
function PGM.Watches.stop()
  local thread = shared.watchResolverThread
  local wake = shared.watchResolverWake

  shared.watchResolverThread = nil
  shared.watchResolverWake = nil

  if thread then
    pcall( function() thread.terminate() end )

    if wake then pcall( function() wake.setEvent() end ) end

    local waited, finished = pcall( function() return thread.waitfor(6000) end )

    if waited and finished then pcall( function() thread.destroy() end ) end
  end

  if wake then pcall( function() wake.destroy() end ) end
  return true
end

--- Start / wake background watch resolver
function PGM.Watches.start(state, interval)
  interval = math.max( 50, tonumber(interval) or tonumber(shared.watchResolverInterval) or 200 )
  shared.watchResolverInterval = interval

  if not next(shared.watches) then return true end

  if shared.watchResolverThread then

    if shared.watchResolverWake then shared.watchResolverWake.setEvent() end
    return true
  end

  local wake = createEvent( false, false )
  local processId = getOpenedProcessID()

  shared.watchResolverWake = wake
  shared.watchResolverThread = createThread(

    function(thread)
      thread.Name = 'PGMDumper field-symbol resolver'
      thread.freeOnTerminate(false)

      while not thread.Terminated do

        wake.waitFor( shared.watchResolverInterval or interval )

        if thread.Terminated then break end

        if PGM.State.runtime ~= state or state.status ~= 'ready' or getOpenedProcessID() ~= processId then break end

        if next(shared.watches) then
          pcall( PGM.Watches.refresh )
        end

      end

    end

  )

  wake.setEvent()
  return true
end

function PGM.Watches.createCommon(fields, options)
  PGM.Lifecycle.ensureReady()
  options = options or {}

  local prefix = options.prefix or 'common'

  if not PGM.Reflection.isIdentifier(prefix) then return nil, 'prefix must be a valid reflected symbol prefix' end

  local normalized = PGM.Reflection.normalizeFields( fields, 'auto' )
  if #normalized == 0 then return nil, 'at least one reflected field required' end

  local symbols = {}

  for index, field in ipairs(normalized) do

    if not PGM.Reflection.isIdentifier(field.selector) then return nil, ('invalid reflected field at index %d: %s'):format( index, tostring(field.selector) ) end

    if field.kind ~= 'auto' and field.kind ~= 'variable' and field.kind ~= 'switch' then return nil, ('invalid field kind at index %d: %s'):format( index, tostring(field.kind) ) end

    local symbol = field.symbol or (prefix .. '.' .. field.selector)

    if not PGM.Reflection.isSymbolName(symbol) then return nil, ('invalid symbol for field %s: %s'):format( field.selector, tostring(symbol) ) end

    if symbols[symbol] then return nil, 'duplicate watched symbol: ' .. symbol end

    if not shared.symbols[symbol] and PGM.Symbols.getAddress(symbol) then return nil, 'symbol is already owned: ' .. symbol end

    symbols[symbol] = true
  end

  local id = tostring( options.id or prefix )

  if id == '' then return nil, 'watch id cannot be empty' end

  for otherId, other in pairs(shared.watches) do

    if tostring(otherId) ~= id then

      for symbol in pairs(other.symbols or other.bindings or {}) do

        if symbols[symbol] then return nil, ('symbol %s is owned by watch %s'):format( symbol, tostring(otherId) ) end

      end

    end

  end

  PGM.Watches.stop()
  PGM.Watches.removeUnlocked(id)

  local watch =
  {
    id = id,
    scope = 'common',
    fields = normalized,
    prefix = prefix,
    bindings = {},
    symbols = symbols
  }

  shared.watches[id] = watch
  PGM.Watches.refresh()
  PGM.Watches.start( PGM.State.runtime, options.interval )

  return watch,
  {
    queued = watch.error ~= nil,
    ready = watch.error == nil,
    error = watch.error,
    bindings = watch.bindings
  }
end

function PGM.Watches.removeUnlocked(id)
  local watch = shared.watches[id]
  if not watch then return false end

  local changedSymbols = {}

  for name in pairs(watch.bindings or {}) do
    PGM.Symbols.unregister(name)
    changedSymbols[name] = true
  end

  shared.watches[id] = nil

  PGM.Symbols.reinterpretRecords(changedSymbols)
  return true
end

function PGM.Watches.remove(id)
  local state = PGM.State.runtime

  PGM.Watches.stop()

  local removed = PGM.Watches.removeUnlocked(id)

  if state and state.status == 'ready' and state.processId == getOpenedProcessID() and next(shared.watches) then
    PGM.Watches.start(state)
  end

  return removed
end

function PGM.Watches.createObject(objectName, fields, options)
  PGM.Lifecycle.ensureReady()
  options = options or {}

  if not PGM.Reflection.isIdentifier(objectName) then
    return nil, 'objectName must match a reflected object identifier'
  end

  local normalized = PGM.Reflection.normalizeFields( fields, 'auto' )
  if #normalized == 0 then return nil, 'at least one reflected field required' end

  local symbols = {}

  for index, field in ipairs(normalized) do

    if not PGM.Reflection.isIdentifier(field.selector) then
      return nil, ('invalid reflected field at index %d: %s'):format( index, tostring(field.selector) )
    end

    if field.kind ~= 'auto' and field.kind ~= 'variable' and field.kind ~= 'switch' then
      return nil, ('invalid field kind at index %d: %s'):format( index, tostring(field.kind) )
    end

    local symbol = field.symbol or (objectName .. '.' .. field.selector)

    if not PGM.Reflection.isSymbolName(symbol) then
      return nil, ('invalid symbol for field %s: %s'):format( field.selector, tostring(symbol) )
    end

    if symbols[symbol] then return nil, 'duplicate watched symbol: ' .. symbol end

    if not shared.symbols[symbol] and PGM.Symbols.getAddress(symbol) then return nil, 'symbol is already owned: ' .. symbol end

    symbols[symbol] = true
  end

  local id = tostring( options.id or objectName )

  if id == '' then return nil, 'watch id cannot be empty' end

  for otherId, other in pairs(shared.watches) do

    if tostring(otherId) ~= id then

      for symbol in pairs(other.symbols or other.bindings or {}) do

        if symbols[symbol] then return nil, ('symbol %s is owned by watch %s'):format( symbol, tostring(otherId) ) end

      end

    end

  end

  -- default ID is the reflected object name
  PGM.Watches.stop()
  PGM.Watches.removeUnlocked(id)

  local watch =
  {
    id = id,
    scope = 'object',
    objectName = objectName,
    selector = objectName,
    fields = normalized,
    bindings = {},
    symbols = symbols
  }

  shared.watches[id] = watch
  PGM.Watches.refresh()
  PGM.Watches.start( PGM.State.runtime, options.interval )

  return watch,
  {
    queued = watch.error ~= nil,
    ready = watch.error == nil,
    error = watch.error,
    instanceId = watch.instanceId,
    bindings = watch.bindings
  }
end

-- ///---///--///---///--///---///--///---///--///---///--///---///--///--///--///--///--///--///--///--///--///--///--/// RUNTIME API

function PGM.Lifecycle.initialize(options)

  PGM.State.log = ''
  PGM.State.logRuntime = nil

  options = options or {}
  local previousState = PGM.State.runtime

  PGM.Watches.stop()

  options.maxEntries = math.max( 64, math.min( tonumber(options.maxEntries) or 0x10000, 250000 ) )

  local state, resolveError, evidence = PGM.Runtime.Discovery.resolve(options)

  PGM.State.detectionEvidence = evidence or {}

  if not state then
    PGM.State.lastError = resolveError
    PGM.Lifecycle.log( 'initialization failed: ' .. tostring(resolveError) )

    if previousState and previousState.status == 'ready' and previousState.processId == getOpenedProcessID() then
      PGM.Watches.start( previousState, options.watchInterval )
    end

    return nil, resolveError
  end

  if PGM.State.runtime then
    PGM.Runtime.Instances.releaseSnapshot( PGM.State.runtime )
  end

  PGM.State.runtime = state
  PGM.State.logRuntime = state
  state.log = PGM.State.log
  PGM.State.lastError = nil
  
  PGM.Symbols.register( 'GameManager', state.manager )
  PGM.Symbols.register( 'ProjectData', state.projectData )
  PGM.Symbols.register( 'PlayData', state.playData )

  PGM.Watches.refresh()
  PGM.Watches.start( state, options.watchInterval )
  return state
end

function PGM.API.pgm_initDumper(options)
  return PGM.Lifecycle.initialize(options)
end

function PGM.API.pgm_getState() return
  PGM.State.runtime
end

function PGM.API.pgm_getLog()
  return PGM.State.log or ''
end

function PGM.API.pgm_getStatus()
  
  if PGM.State.runtime and PGM.State.runtime.processId == getOpenedProcessID() then
    return PGM.State.runtime.status, PGM.State.lastError
  end

  return 'idle', PGM.State.lastError
end

function PGM.API.pgm_getLayout()
  return PGM.Lifecycle.ensureReady().profile
end

function PGM.API.pgm_getVersion()
  return PGM.Lifecycle.ensureReady().profile.id
end

function PGM.API.pgm_listProjectObjects(pattern)
  return PGM.Runtime.Project.list( PGM.Lifecycle.ensureReady(), 'object', pattern )
end

function PGM.API.pgm_listScenes(pattern)
  return PGM.Runtime.Project.list( PGM.Lifecycle.ensureReady(), 'scene', pattern )
end

function PGM.API.pgm_listProjectVariables(pattern)
  return PGM.Runtime.Project.variables( PGM.Lifecycle.ensureReady(), pattern )
end

function PGM.API.pgm_listProjectSwitches(pattern)
  return PGM.Runtime.Project.switches( PGM.Lifecycle.ensureReady(), pattern )
end

function PGM.API.pgm_listPlugins(pattern)
  return PGM.Runtime.Project.list( PGM.Lifecycle.ensureReady(), 'plugin', pattern )
end

function PGM.API.pgm_listDatabases(pattern)
  return PGM.Runtime.Project.list( PGM.Lifecycle.ensureReady(), 'database', pattern )
end

function PGM.API.pgm_listCommonVariables(pattern)
  return PGM.Runtime.Project.commonVariables( PGM.Lifecycle.ensureReady(), pattern )
end

function PGM.API.pgm_listCommonSwitches(pattern)
  return PGM.Runtime.Project.commonSwitches( PGM.Lifecycle.ensureReady(), pattern )
end

function PGM.API.pgm_listInstances(pattern)
  return PGM.Runtime.Instances.list( PGM.Lifecycle.ensureReady(), pattern )
end

function PGM.API.pgm_listInstanceVariables(selector, pattern)
  return PGM.Runtime.Instances.variables( PGM.Lifecycle.ensureReady(), selector, pattern )
end

function PGM.API.pgm_listInstanceSwitches(selector, pattern)
  return PGM.Runtime.Instances.switches( PGM.Lifecycle.ensureReady(), selector, pattern )
end

function PGM.API.pgm_findInstanceVariable(selector, field)
  return PGM.Runtime.Instances.findValue( PGM.Lifecycle.ensureReady(), selector, field, 'variable' )
end

function PGM.API.pgm_findInstanceSwitch(selector, field)
  return PGM.Runtime.Instances.findValue( PGM.Lifecycle.ensureReady(), selector, field, 'switch' )
end

function PGM.API.pgm_getInstanceVariableAddress(selector, field)
  
  local item, itemError = PGM.API.pgm_findInstanceVariable( selector, field )

  return item and item.valueAddress or nil, itemError
end

function PGM.API.pgm_getInstanceSwitchAddress(selector, field)

  local item, itemError = PGM.API.pgm_findInstanceSwitch( selector, field )

  return item and item.valueAddress or nil, itemError
end

function PGM.Values.findCommon(field, kind)

  local values, valueError = kind == 'switch' and PGM.Runtime.Project.commonSwitches( PGM.Lifecycle.ensureReady() ) or PGM.Runtime.Project.commonVariables( PGM.Lifecycle.ensureReady() )
  if not values then return nil, valueError end

  local item = PGM.Reflection.find( values, field )

  return item, item and nil or (kind .. ' not found: ' .. tostring(field))
end

function PGM.API.pgm_findCommonVariable(field)
  return PGM.Values.findCommon( field, 'variable' )
end

function PGM.API.pgm_findCommonSwitch(field)
  return PGM.Values.findCommon( field, 'switch' )
end

function PGM.API.pgm_getCommonVariableAddress(field)
  local item, err = PGM.Values.findCommon(field, 'variable')
  return item and item.valueAddress or nil, err
end

function PGM.API.pgm_getCommonSwitchAddress(field)
  local item, err = PGM.Values.findCommon( field, 'switch' )
  return item and item.valueAddress or nil, err
end

function PGM.Values.write(item, value)

  if not item or not item.valueAddress then return nil, 'value descriptor is invalid' end

  local ok, writeError

  if item.kind == 'switch' then -- TODO: writeBytes returns what?
    ok = writeBytes( item.valueAddress, value and 1 or 0 )
  else
    ok = writeDouble( item.valueAddress, tonumber(value) )
  end

  if not ok then return nil, tostring(writeError) end

  return true
end

function PGM.API.pgm_watchCommonFields(fields, options)
  return PGM.Watches.createCommon( fields, options )
end

function PGM.API.pgm_watchObjectFields(objectName, fields, options)
  return PGM.Watches.createObject( objectName, fields, options )
end

function PGM.Watches.all()
  return shared.watches
end

function PGM.Watches.objectStatus()
  local result = {}

  for id, watch in pairs( shared.watches ) do

    if watch.scope == 'object' then

      local copy =
      {
        id = id,
        objectName = watch.objectName,
        instanceId = watch.instanceId,
        instanceAddress = watch.instanceAddress,
        error = watch.error,
        ready = watch.error == nil,
        fields = {}
      }

      for index, field in ipairs(watch.fields or {}) do

        local symbol = field.symbol or (watch.objectName .. '.' .. field.selector)

        copy.fields[index] =
        {
          field = field.selector,
          kind = watch.resolvedKinds and watch.resolvedKinds[ field.selector ] or field.kind,
          symbol = symbol,
          registered = watch.bindings[ symbol ] ~= nil,
          address = watch.bindings[ symbol ],
          error = watch.fieldErrors and watch.fieldErrors[ tostring( field.selector ) ] or watch.error
        }

        if not copy.fields[index].registered then copy.ready = false end
      end

      result[id] = copy
    end
  end

  return result
end

function PGM.Watches.forceRefresh()
  local state = PGM.State.runtime

  PGM.Watches.stop()

  local ok, refreshed, refreshError = pcall( PGM.Watches.refresh )

  if state and state.status == 'ready' and state.processId == getOpenedProcessID() and next(shared.watches) then
    PGM.Watches.start(state)
  end

  if not ok then return nil, refreshed end
  return refreshed, refreshError
end

function PGM.API.pgm_getFieldWatches()
  return PGM.Watches.all()
end

function PGM.API.pgm_getObjectFieldWatches()
  return PGM.Watches.objectStatus()
end


function PGM.API.pgm_unwatchFields(id)
  if type(id) == 'table' then id = id.id end
  return PGM.Watches.remove(id)
end

function PGM.API.pgm_unwatchObjectFields(id)
  if type(id) == 'table' then id = id.id end
  return PGM.Watches.remove( tostring(id) )
end

function PGM.Structures.createLayouts()
  return PGM.Helpers.onMainThread( PGM.Runtime.Structures.createLayouts )
end

function PGM.Structures.createInstanceOverview()
  local state = PGM.Lifecycle.ensureReady()

  return PGM.Helpers.onMainThread(
    function()

      local structure, snapshot, structureError = PGM.Runtime.Structures.createInstanceOverview( state )
      if not structure then return nil, structureError end

      PGM.Symbols.register( 'InstanceIndex', snapshot.address )
      
      return structure, snapshot
    end
  )
end

function PGM.Structures.openInstanceOverview()
  local state = PGM.Lifecycle.ensureReady()

  return PGM.Helpers.onMainThread(
    function()
      local structure, snapshot, structureError = PGM.Runtime.Structures.createInstanceOverview( state )
      if not structure then error(structureError, 2) end

      PGM.Symbols.register( 'InstanceIndex', snapshot.address )

      local form = createStructureForm()
      form.Column[0].AddressText = 'InstanceIndex'
      form.MainStruct = structure
      
      return form, structure, snapshot
    end)
end

function PGM.Dumps.runtime(path)
  return PGM.Runtime.Dump.runtime( PGM.Lifecycle.ensureReady(), path )
end

function PGM.Lifecycle.cleanup()
  PGM.Watches.stop()

  for _, watch in pairs(shared.watches) do
    watch.bindings = {}
  end

  if PGM.State.runtime then
    PGM.Runtime.Instances.releaseSnapshot(PGM.State.runtime)
  end

  PGM.Symbols.clear()
  PGM.State.logRuntime = nil
  PGM.State.runtime = nil
  return true
end

function PGM.API.pgm_openInstanceOverview()
  return PGM.Structures.openInstanceOverview()
end

function PGM.API.pgm_dumpRuntime(path)
  return PGM.Dumps.runtime(path)
end

function PGM.API.pgm_cleanup()
  return PGM.Lifecycle.cleanup()
end

local exports =
{
  'pgm_attachToTable',
  'pgm_initDumper',
  'pgm_getState',
  'pgm_getLog',
  'pgm_getStatus',
  'pgm_getLayout',
  'pgm_getVersion',
  'pgm_listProjectObjects',
  'pgm_listScenes',
  'pgm_listProjectVariables',
  'pgm_listProjectSwitches',
  'pgm_listPlugins',
  'pgm_listDatabases',
  'pgm_listCommonVariables',
  'pgm_listCommonSwitches',
  'pgm_listInstances',
  'pgm_listInstanceVariables',
  'pgm_listInstanceSwitches',
  'pgm_findInstanceVariable',
  'pgm_findInstanceSwitch',
  'pgm_getInstanceVariableAddress',
  'pgm_getInstanceSwitchAddress',
  'pgm_findCommonVariable',
  'pgm_findCommonSwitch',
  'pgm_getCommonVariableAddress',
  'pgm_getCommonSwitchAddress',
  'pgm_watchCommonFields',
  'pgm_watchObjectFields',
  'pgm_getFieldWatches',
  'pgm_getObjectFieldWatches',
  'pgm_unwatchFields',
  'pgm_unwatchObjectFields',
  'pgm_openInstanceOverview',
  'pgm_dumpRuntime',
  'pgm_cleanup'
}

for _, name in ipairs(exports) do
  _G[name] = PGM.API[name]
end

-- ///---///--///---///--///---///--///--///---///--///---///--///---///--///--///--///--///--///--///--///--///--///--/// GUI & PROCESS LIFECYCLE

function PGM.GUI.destroyMenu()

  if not inMainThread() then return PGM.Helpers.onMainThread(PGM.GUI.destroyMenu) end

  if shared.menu then
    pcall(function() shared.menu.destroy() end)
    shared.menu = nil
  end

  if MainForm and MainForm.Menu then
    local root = MainForm.Menu.Items

    for index = root.Count - 1, 0, -1 do

      if root[ index ] and root[ index ].Name == 'miPGMDumper' then
        root[index].destroy()
      end

    end
    
  end

end

function PGM.GUI.addMenuItem(parent, name, caption, callback)
  
  local item = createMenuItem(parent)
  item.Name = name
  item.Caption = caption
  item.OnClick = callback

  parent.add(item)
  return item
end

function PGM.GUI.createMenu(mode)

  if not inMainThread() then return PGM.Helpers.onMainThread(PGM.GUI.createMenu, mode) end

  if not MainForm or not MainForm.Menu then return end

  PGM.GUI.destroyMenu()

  local menu = createMenuItem( MainForm.Menu )

  menu.Name = 'miPGMDumper'
  menu.Caption = 'PGMDumper'
  shared.menu = menu

  PGM.GUI.addMenuItem( menu, 'miPGMDumperInit', mode == 'ready' and 'Rescan runtime' or 'Init runtime',
    function()
      local state, initError = PGM.API.pgm_initDumper()

      if state then
        PGM.GUI.createMenu('ready')
      end
    end
  )

  PGM.GUI.addMenuItem( menu, 'miPGMDumperAttach', 'Append script to table',
    function()
      local ok, attachError = PGM.API.pgm_attachToTable()

      if not ok then
        PGM.Lifecycle.log( 'table attachment failed: ' .. tostring(attachError) )
      else
        PGM.Lifecycle.log('portable runtime attached to table')
      end
    end
  )

  if mode == 'ready' then
    PGM.GUI.addMenuItem( menu, 'miPGMDumperDump', 'Dump runtime',
      function()
        local path, stats = PGM.API.pgm_dumpRuntime()

        if path then
          PGM.Lifecycle.log( ('wrote %s (%d objects, %d instances, %d variables, %d switches)'):format( path, stats.objectCount, stats.instanceCount, stats.variableCount, stats.switchCount ) )
        else
          PGM.Lifecycle.log( 'runtime dump failed: ' .. tostring(stats) )
        end
      end
    )

    PGM.GUI.addMenuItem( menu, 'miPGMDumperDissect', 'Dissect live instances',
      function()
        local ok, result = pcall( PGM.API.pgm_openInstanceOverview )
        if not ok then
          PGM.Lifecycle.log( 'instance overview failed: ' .. tostring(result) )
        end
      end
    )

  end

  local helpIndex = MainForm.miHelp and MainForm.miHelp.MenuIndex or MainForm.Menu.Items.Count

  MainForm.Menu.Items.insert( helpIndex, menu )
end

function PGM.GUI.detectProcess(processId, generation)
  createThread(
    function(thread)
      thread.Name = 'PGMDumper process detector'

      local ok, detected, evidence = pcall(PGM.Runtime.Discovery.couldBePixelGameMaker)

      if shared.processGeneration ~= generation or getOpenedProcessID() ~= processId then return end

      PGM.State.detectionEvidence = ok and evidence or {}

      if ok and detected then
        PGM.Helpers.onMainThread(PGM.GUI.createMenu, 'idle')
      end

    end
  )

end

function PGM.GUI.installProcessListener()
  if not inMainThread() then return PGM.Helpers.onMainThread(PGM.GUI.installProcessListener) end

  if not MainForm then return end

  local hookState = package.loaded[ 'PGMDumper.processOpenedHook' ]

  if type(hookState) ~= 'table' then
    hookState = {}
    package.loaded['PGMDumper.processOpenedHook'] = hookState
  end

  hookState.callback = function(processId)

    shared.processGeneration = (shared.processGeneration or 0) + 1

    local generation = shared.processGeneration

    PGM.API.pgm_cleanup()
    PGM.GUI.destroyMenu()
    PGM.State.lastError = nil

    if PGM.Lifecycle.isUsableProcessId(processId) then
      PGM.GUI.detectProcess( processId, generation )
    end
  end

  if not hookState.installed then

    local previous = MainForm.OnProcessOpened

    MainForm.OnProcessOpened = function(processId, processHandle, caption)

      if previous then previous( processId, processHandle, caption ) end

      if hookState.callback then hookState.callback( processId ) end
    end

    hookState.installed = true
  end

  local processId = getOpenedProcessID()
  if PGM.Lifecycle.isUsableProcessId(processId) then
    hookState.callback(processId)
  end
end

if getCEVersion() < CE_VERSION_SUPPORTED then
  PGM.Lifecycle.log( ('Cheat Engine %.1f or newer required'):format(CE_VERSION_SUPPORTED) )
end

PGM.GUI.installProcessListener()

return PGM.API