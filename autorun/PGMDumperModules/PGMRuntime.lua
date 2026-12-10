--[[
  PGMDumper — Pixel Game Maker MV runtime reflection for Cheat Engine
  Copyright (C) 2026 palepine

  This program is free software: you can redistribute it and/or modify it under
  the terms of the GNU General Public License as published by the Free Software
  Foundation, either version 3 of the License, or (at your option) any later version.
]]

local Runtime =
{
  Memory = {},
  Helpers = {},
  Discovery = {},
  Exports = {},
  Containers = {},
  Project = {},
  Instances = {},
  Structures = {},
  Dump = {}
}

local PROFILE =
{
  id = 'pgmmv-player-1.0.6-x86',
  pointerSize = 4,
  gameManager =
  {
    projectData = 0x40,
    playData = 0x44,
    currentScene = 0x48
  },
  projectData =
  {
    sceneList = 0x80,
    variableList = 0xA0,
    switchList = 0xA4,
    textList = 0xA8,
    objectList = 0xB0,
    pluginList = 0xCC,
    databaseList = 0xD0
  },
  playData =
  {
    commonSwitchList = 0x18,
    commonVariableList = 0x1C,
    objectList = 0x20
  },
  baseData =
  {
    id = 0x18,
    name = 0x1C
  },
  variableData =
  {
    initialValue = 0x20
  },
  switchData =
  {
    initialValue = 0x20
  },
  playVariable =
  {
    value = 0x28,
    definition = 0x44
  },
  playSwitch =
  {
    value = 0x21,
    definition = 0x28
  },
  playObject =
  {
    id = 0x18,
    objectId = 0x1C,
    switchList = 0x20,
    variableList = 0x24,
    objectData = 0x28
  },
  objectData =
  {
    variableList = 0x260,
    switchList = 0x264
  },
  scene =
  {
    layerList = 0x288
  },
  sceneLayer =
  {
    objectList = 0x298
  },
  object =
  {
    objectData = 0x28C,
    sceneLayer = 0x308,
    playObjectData = 0x310
  },
  cocos =
  {
    container = 0x1C,
    dictionaryObject = 0x104,
    dictionaryHandle = 0x108,
    dictionaryNext = 0x110,
    hashTableCount = 0x0C,
    arrayCount = 0x00,
    arrayObjects = 0x08,
    stringData = 0x1C,
    stringSize = 0x2C,
    stringCapacity = 0x30
  }
}

local REQUIRED_EXPORTS =
{
  gameManager = '?_gameManager@GameManager@@0PAV1@A',
  getProjectData = '?getProjectData@GameManager@@UBEPAVProjectData@data@agtk@@XZ',
  getPlayData = '?getPlayData@GameManager@@UBEPAVPlayData@data@agtk@@XZ',
  getCurrentScene = '?getCurrentScene@GameManager@@UBEPAVScene@agtk@@XZ',
  getSceneLayerList = '?getSceneLayerList@Scene@agtk@@UBEPAV__Dictionary@cocos2d@@XZ',
  getObjectList = '?getObjectList@SceneLayer@agtk@@UBEPAV__Array@cocos2d@@XZ',
  getPlayObjectData = '?getPlayObjectData@Object@agtk@@UBEPAVPlayObjectData@data@2@XZ',
  getVariableValue = '?getValue@PlayVariableData@data@agtk@@QAENXZ'
}

function Runtime.Memory.readStringSafe(address, maximum)
  if type(address) ~= 'number' or address == 0 then return nil end
  return readString( address, maximum or 256, false )
end

function Runtime.Memory.isPointer(value) -- TODO: dereference
  return type(value) == 'number' and value >= 0x10000 and value <= 0xFFF00000
end

function Runtime.Helpers.copyTable(source)
  local result = {}

  for key, value in pairs(source or {}) do
    result[key] = type(value) == 'table' and Runtime.Helpers.copyTable(value) or value
  end

  return result
end

function Runtime.Helpers.matches(value, pattern)

  if pattern == nil or pattern == '' then return true end

  if type(pattern) == 'number' then
    return value == pattern
  end

  return tostring(value or ''):lower():find( tostring(pattern):lower(), 1, true ) ~= nil
end

function Runtime.Memory.describeModule(module)
  if not module then return nil end

  local path = module.PathToFile or module.path or ''
  local name = extractFileName(path)

  if name == '' then name = tostring( module.Name or module.name or '' ) end

  return
  {
    name = name,
    address = module.Address or module.address,
    size = module.Size or module.size or 0,
    path = path
  }
end

function Runtime.Memory.mainModule()
  local modules = enumModules and enumModules() or {}
  local processName = extractFileName( process or '' ):lower()

  for _, module in ipairs(modules or {}) do
    local descriptor = Runtime.Memory.describeModule(module)

    if descriptor and descriptor.name:lower() == processName and type(descriptor.address) == 'number' then
      return descriptor
    end

  end

  return Runtime.Memory.describeModule( modules[1] )
end

-- ///---///--///---///--///---///--///--///---///--///---///--///---///--///--///--///--///--///--///--///--///--///--/// PE EXPORTS

--- Parse PE export directory
-- @param module table
-- @return table|nil @ name -> absolute address
function Runtime.Exports.read(module)

  if not module or not Runtime.Memory.isPointer( module.address ) then return nil, 'main module unavailable' end

  if readSmallInteger( module.address ) ~= 0x5A4D then return nil, 'main module has no MZ header' end

  local peOffset = readInteger( module.address + 0x3C )

  if not peOffset or readInteger( module.address + peOffset ) ~= 0x00004550 then return nil, 'main module has no PE header' end

  local optional = module.address + peOffset + 0x18

  local magic = readSmallInteger(optional)

  if magic ~= 0x10B then return nil, 'PGMMV player must be opened as an x86 process' end

  local exportRva = readInteger( optional + 0x60 )
  if not exportRva or exportRva == 0 then return nil, 'main module has no export directory' end

  local directory = module.address + exportRva

  local functionCount = readInteger( directory + 0x14 ) or 0
  local nameCount = readInteger( directory + 0x18 ) or 0
  local functionTable = readInteger( directory + 0x1C )
  local nameTable = readInteger( directory + 0x20 )
  local ordinalTable = readInteger( directory + 0x24 )

  if nameCount < 1 or nameCount > 100000 or functionCount < 1 then return nil, 'invalid export table counts' end

  if not functionTable or not nameTable or not ordinalTable then return nil, 'incomplete export directory' end

  local exports = {}

  for index = 0, nameCount - 1 do

    local nameRva = readInteger( module.address + nameTable + index * 4 )
    local ordinal = readSmallInteger( module.address + ordinalTable + index * 2 )

    if nameRva and ordinal and ordinal < functionCount then

      local name = Runtime.Memory.readStringSafe( module.address + nameRva, 512 )
      local functionRva = readInteger( module.address + functionTable + ordinal * 4 )

      if name and functionRva and functionRva ~= 0 then
        exports[name] = module.address + functionRva
      end
    end

  end

  return exports
end

function Runtime.Discovery.accessorOffset(address)

  if not Runtime.Memory.isPointer(address) then return nil end

  local bytes = readBytes( address, 8, true )
  if type(bytes) ~= 'table' then return nil end

  if bytes[1] == 0x8B and bytes[2] == 0x41 and bytes[4] == 0xC3 then
    return bytes[3]
  end

  if bytes[1] == 0x8B and bytes[2] == 0x81 and bytes[7] == 0xC3 then
    return bytes[3] + bytes[4] * 0x100 + bytes[5] * 0x10000 + bytes[6] * 0x1000000
  end

  return nil
end

--- Detect a Pixel Game Maker MV runtime using named exports
function Runtime.Discovery.couldBePixelGameMaker()
  
  local evidence = {}
  
  local module = Runtime.Memory.mainModule()
  if not module then return false, evidence end

  evidence[#evidence + 1] =
  {
    kind = 'module',
    value = module.name,
    passed = true
  }

  local exports, exportError = Runtime.Exports.read( module )

  if not exports then
    evidence[ #evidence + 1 ] =
    {
      kind = 'exports',
      value = exportError,
      passed = false
    }

    return false, evidence
  end

  local passed, required = 0, 0

  for key, name in pairs(REQUIRED_EXPORTS) do
    required = required + 1

    local found = exports[name] ~= nil

    evidence[ #evidence + 1 ] =
    {
      kind = 'export',
      key = key,
      value = name,
      address = exports[name],
      passed = found
    }

    if found then
      passed = passed + 1
    end
  end

  return passed == required, evidence
end

function Runtime.Discovery.validateAccessors(exports)
  local checks =
  {
    { REQUIRED_EXPORTS.getProjectData, PROFILE.gameManager.projectData },
    { REQUIRED_EXPORTS.getPlayData, PROFILE.gameManager.playData },
    { REQUIRED_EXPORTS.getCurrentScene, PROFILE.gameManager.currentScene },
    { REQUIRED_EXPORTS.getSceneLayerList, PROFILE.scene.layerList },
    { REQUIRED_EXPORTS.getObjectList, PROFILE.sceneLayer.objectList },
    { REQUIRED_EXPORTS.getPlayObjectData, PROFILE.object.playObjectData }
  }

  for _, check in ipairs(checks) do

    local actual = Runtime.Discovery.accessorOffset( exports[check[1]] )

    if actual ~= check[2] then return nil, ('accessor %s resolved offset 0x%s, expected 0x%X'):format( check[1], actual and ('%X'):format(actual) or '?', check[2] ) end

  end

  local valueBytes = readBytes( exports[ REQUIRED_EXPORTS.getVariableValue ], 4, true )

  if type(valueBytes) ~= 'table' or valueBytes[1] ~= 0xDD or valueBytes[2] ~= 0x41 or valueBytes[3] ~= PROFILE.playVariable.value then
    return nil, 'PlayVariableData value accessor incompatible'
  end

  return true
end

--- Resolve and validate the live runtime
function Runtime.Discovery.resolve(options)
  
  options = options or {}

  local detected, evidence = Runtime.Discovery.couldBePixelGameMaker()
  if not detected then return nil, 'opened process isnt a supported Pixel Game Maker MV player', evidence end

  local module = Runtime.Memory.mainModule()

  local exports, exportError = Runtime.Exports.read( module )
  if not exports then return nil, exportError, evidence end

  local valid, validationError = Runtime.Discovery.validateAccessors( exports )
  if not valid then return nil, validationError, evidence end

  local managerStorage = exports[ REQUIRED_EXPORTS.gameManager ]
  local manager = readPointer( managerStorage )
  
  if not Runtime.Memory.isPointer(manager) then
    return nil, 'GameManager singleton is not initialized', evidence
  end

  local projectData = readPointer( manager + PROFILE.gameManager.projectData )

  local playData = readPointer( manager + PROFILE.gameManager.playData )

  if not Runtime.Memory.isPointer(projectData) or not Runtime.Memory.isPointer(playData) then
    return nil, 'GameManager data roots not initialized', evidence
  end

  local state =
  {
    status = 'ready',
    processId = getOpenedProcessID(),
    module = module,
    exports = exports,
    profile = Runtime.Helpers.copyTable(PROFILE),
    evidence = evidence,
    managerStorage = managerStorage,
    manager = manager,
    projectData = projectData,
    playData = playData,
    options = options,
    snapshots = {}
  }

  local objects, objectError = Runtime.Containers.dictionary( readPointer( projectData + PROFILE.projectData.objectList ), options.maxEntries )

  if not objects then return nil, 'project object list validation failed: ' .. tostring(objectError), evidence end

  state.projectObjectCount = #objects
  return state
end

--- Refresh roots which can change during a project/scene transition
function Runtime.Discovery.refresh(state)
  
  local manager = readPointer( state.managerStorage )
  if not Runtime.Memory.isPointer(manager) then return nil, 'GameManager singleton disappeared' end

  state.manager = manager
  state.projectData = readPointer( manager + PROFILE.gameManager.projectData )
  state.playData = readPointer( manager + PROFILE.gameManager.playData )
  state.currentScene = readPointer( manager + PROFILE.gameManager.currentScene )

  if not Runtime.Memory.isPointer(state.projectData) or not Runtime.Memory.isPointer(state.playData) then return nil, 'runtime data roots disappeared' end
  return true
end

-- ///---///--///---///--///---///--///--///---///--///---///--///---///--///--///--///--///--///--///--///--///--///--/// COCOS CONTAINERS

--- Decode cocos2d::__String / MSVC x86 std::string
function Runtime.Containers.string(address, maximum)

  if not Runtime.Memory.isPointer(address) then return nil end
  maximum = maximum or 4096

  local size = readInteger( address + PROFILE.cocos.stringSize )

  local capacity = readInteger( address + PROFILE.cocos.stringCapacity )

  if not size or not capacity or size > maximum or capacity < size or capacity > 0x1000000 then return nil end

  local dataAddress = address + PROFILE.cocos.stringData

  if capacity >= 16 then
    dataAddress = readPointer(dataAddress)
  end

  if not Runtime.Memory.isPointer(dataAddress) then
    return size == 0 and '' or nil
  end

  if size == 0 then
    return ''
  end

  return Runtime.Memory.readStringSafe( dataAddress, size )
end

--- Enumerate cocos2d::__Dictionary without target-side calls
function Runtime.Containers.dictionary(address, maximum)
  
  maximum = math.max( 1, math.min( tonumber(maximum) or 0x10000, 250000 ) )
  if not Runtime.Memory.isPointer(address) then return nil, 'dictionary pointer is invalid' end

  local element = readPointer( address + PROFILE.cocos.container )
  if not element then return nil, 'dictionary head is unreadable' end

  if element == 0 then
    return {}
  end

  if not Runtime.Memory.isPointer(element) then return nil, 'dictionary head is invalid' end

  local hashTable = readPointer( element + PROFILE.cocos.dictionaryHandle )

  local expected = hashTable and readInteger( hashTable + PROFILE.cocos.hashTableCount ) or nil
  if expected and expected > maximum then return nil, 'dictionary count exceeds safety limit' end

  local result, visited = {}, {}

  while element and element ~= 0 do

    if not Runtime.Memory.isPointer(element) then return nil, 'dictionary chain contains an invalid pointer' end

    if visited[ element ] then return nil, 'dictionary chain contains a cycle' end
    if #result >= maximum then return nil, 'dictionary chain exceeds safety limit' end

    visited[ element ] = true

    local value = readPointer( element + PROFILE.cocos.dictionaryObject )
    local integerKey = readInteger( element + 0x100 )
    local stringKey = Runtime.Memory.readStringSafe( element, 256 )

    result[ #result + 1 ] =
    {
      element = element,
      address = value,
      integerKey = integerKey,
      stringKey = stringKey
    }

    element = readPointer( element + PROFILE.cocos.dictionaryNext )
  end

  if expected and expected ~= #result then return nil, ('dictionary count mismatch (%d/%d)'):format( #result, expected ) end
  return result
end

--- Enumerate cocos2d::__Array without target-side calls
function Runtime.Containers.array(address, maximum)

  maximum = math.max( 1, math.min( tonumber(maximum) or 0x10000, 250000 ) )
  if not Runtime.Memory.isPointer(address) then return nil, 'array pointer is invalid' end

  local data = readPointer( address + PROFILE.cocos.container )
  if not Runtime.Memory.isPointer(data) then return nil, 'array data is invalid' end

  local count = readInteger( data + PROFILE.cocos.arrayCount )
  local objects = readPointer( data + PROFILE.cocos.arrayObjects )

  if not count or count > maximum then return nil, 'array count exceeds safety limit' end

  if count > 0 and not Runtime.Memory.isPointer(objects) then return nil, 'array object storage is invalid' end

  local result = {}

  for index = 0, count - 1 do

    local value = readPointer( objects + index * 4 )

    if Runtime.Memory.isPointer(value) then result[ #result + 1 ] =
      {
        index = index,
        address = value
      }
    end

  end

  return result
end

function Runtime.Project.dataRecord(entry)

  local address = entry.address
  if not Runtime.Memory.isPointer(address) then return nil end

  local nameObject = readPointer( address + PROFILE.baseData.name )

  return
  {
    address = address,
    id = readInteger( address + PROFILE.baseData.id ),
    name = Runtime.Containers.string(nameObject) or ('<unnamed @ %08X>'):format(address),
    key = entry.integerKey,
    element = entry.element
  }
end

function Runtime.Project.listDataDictionary(address, pattern, maximum)

  local entries, listError = Runtime.Containers.dictionary( address, maximum )
  if not entries then return nil, listError end

  local result = {}

  for _, entry in ipairs(entries) do

    local record = Runtime.Project.dataRecord(entry)

    if record and (Runtime.Helpers.matches(record.id, pattern) or Runtime.Helpers.matches(record.name, pattern)) then
      result[#result + 1] = record
    end

  end

  table.sort(
              result,
              function(a, b)
                return (a.id or 0) < (b.id or 0)
              end
            )

  return result
end

-- ///---///--///---///--///---///--///--///---///--///---///--///---///--///--///--///--///--///--///--///--///--///--/// PROJECT DATA

function Runtime.Project.list(state, kind, pattern)

  local offset = PROFILE.projectData[ kind .. 'List' ]
  if not offset then return nil, 'unknown project data kind: ' .. tostring(kind) end

  local list = readPointer( state.projectData + offset )

  return Runtime.Project.listDataDictionary( list, pattern, state.options.maxEntries )
end

function Runtime.Project.variables(state, pattern)

  local result, listError = Runtime.Project.list( state, 'variable', pattern )
  if not result then return nil, listError end

  for _, item in ipairs(result) do
    item.initialValue = readDouble( item.address + PROFILE.variableData.initialValue )
  end

  return result
end

function Runtime.Project.switches(state, pattern)
  
  local result, listError = Runtime.Project.list( state, 'switch', pattern )
  if not result then return nil, listError end

  for _, item in ipairs(result) do
    item.initialValue = readByte( item.address + PROFILE.switchData.initialValue )
  end

  return result
end

function Runtime.Project.playValues(dictionary, kind, pattern, maximum)
  local entries, listError = Runtime.Containers.dictionary( dictionary, maximum )
  if not entries then return nil, listError end

  local result = {}

  local layout = kind == 'variable' and PROFILE.playVariable or PROFILE.playSwitch

  for _, entry in ipairs(entries) do

    local address = entry.address

    local definition = Runtime.Memory.isPointer(address) and readPointer( address + layout.definition ) or nil

    if Runtime.Memory.isPointer(definition) then

      local item = Runtime.Project.dataRecord( { address = definition , integerKey = entry.integerKey , element = entry.element } )

      item.runtimeAddress = address
      item.valueAddress = address + layout.value

      if kind == 'variable' then
        item.value = readDouble( item.valueAddress )
      else
        item.value = readByte( item.valueAddress )
      end

      item.kind = kind

      if Runtime.Helpers.matches(item.id, pattern) or Runtime.Helpers.matches(item.name, pattern) then
        result[ #result + 1 ] = item
      end

    end

  end

  table.sort(
              result,
              function(a, b)
                return (a.id or 0) < (b.id or 0)
              end
            )

  return result
end

function Runtime.Project.commonVariables(state, pattern)

  local dictionary = readPointer( state.playData + PROFILE.playData.commonVariableList )

  return Runtime.Project.playValues( dictionary, 'variable', pattern, state.options.maxEntries )
end

function Runtime.Project.commonSwitches(state, pattern)

  local dictionary = readPointer( state.playData + PROFILE.playData.commonSwitchList )

  return Runtime.Project.playValues( dictionary, 'switch', pattern, state.options.maxEntries )
end

-- ///---///--///---///--///---///--///--///---///--///---///--///---///--///--///--///--///--///--///--///--///--///--/// LIVE INSTANCES

function Runtime.Instances.describe(object, layerId)

  if not Runtime.Memory.isPointer(object) then return nil end

  local playObject = readPointer( object + PROFILE.object.playObjectData )

  local objectData = readPointer( object + PROFILE.object.objectData )
  if not Runtime.Memory.isPointer(playObject) or not Runtime.Memory.isPointer(objectData) then return nil end

  local nameObject = readPointer( objectData + PROFILE.baseData.name )

  local item =
  {
    address = object,
    playObjectData = playObject,
    objectData = objectData,
    objectId = readInteger( objectData + PROFILE.baseData.id ),
    name = Runtime.Containers.string(nameObject) or '<unnamed>',
    layerId = layerId,
    variableList = readPointer( playObject + PROFILE.playObject.variableList ),
    switchList = readPointer( playObject + PROFILE.playObject.switchList )
  }

  local variables = Runtime.Project.playValues( item.variableList, 'variable', nil, 256 )

  if variables then

    for _, variable in ipairs(variables) do
      if variable.id == 19 then
        item.instanceId = math.floor( (variable.value or -1) + 0.5 )
      end

      if variable.id == 2 then
        item.hp = variable.value
      end

      if variable.id == 9 then
        item.x = variable.value
      end

      if variable.id == 10 then
        item.y = variable.value
      end

    end

  end

  return item
end

--- Snapshot currently live agtk::Object instances
function Runtime.Instances.list(state, pattern)
  
  local refreshed, refreshError = Runtime.Discovery.refresh( state )
  if not refreshed then return nil, refreshError end

  if not Runtime.Memory.isPointer( state.currentScene ) then
    return {}, 'no current scene'
  end

  local layerDictionary = readPointer( state.currentScene + PROFILE.scene.layerList )

  local layers, layerError = Runtime.Containers.dictionary( layerDictionary, state.options.maxEntries )

  if not layers then return nil, 'scene layer enumeration failed: ' .. tostring(layerError) end

  local result, seen = {}, {}

  for _, layer in ipairs(layers) do

    local objectArray = Runtime.Memory.isPointer(layer.address) and readPointer( layer.address + PROFILE.sceneLayer.objectList ) or nil

    local objects = objectArray and Runtime.Containers.array( objectArray, state.options.maxEntries ) or nil

    for _, object in ipairs(objects or {}) do

      if not seen[ object.address ] then

        seen[ object.address ] = true

        local item = Runtime.Instances.describe( object.address, layer.integerKey )

        if item and (Runtime.Helpers.matches(item.objectId, pattern) or Runtime.Helpers.matches(item.instanceId, pattern) or Runtime.Helpers.matches(item.name, pattern)) then
          result[#result + 1] = item
        end
      end

    end

  end

  table.sort(
              result,
              function(a, b)
                
                if (a.objectId or 0) == (b.objectId or 0) then
                  return (a.instanceId or 0) < (b.instanceId or 0)
                end

                return (a.objectId or 0) < (b.objectId or 0)
              end
            )

  return result
end

function Runtime.Instances.resolve(state, selector)

  if type(selector) == 'table' and Runtime.Memory.isPointer(selector.address) then return selector end

  local instances, instanceError = Runtime.Instances.list( state )
  if not instances then return nil, instanceError end

  for _, item in ipairs(instances) do

    if selector == item.address or selector == item.instanceId then
      return item
    end

  end

  if type(selector) == 'string' then

    for _, item in ipairs(instances) do

      if item.name:lower() == selector:lower() then
        return item
      end

    end

  end

  return nil, 'instance not found: ' .. tostring(selector)
end

function Runtime.Instances.variables(state, selector, pattern)

  local instance, instanceError = Runtime.Instances.resolve( state, selector )
  if not instance then return nil, instanceError end

  return Runtime.Project.playValues( instance.variableList, 'variable', pattern, state.options.maxEntries )
end

function Runtime.Instances.switches(state, selector, pattern)

  local instance, instanceError = Runtime.Instances.resolve( state, selector )
  if not instance then return nil, instanceError end

  return Runtime.Project.playValues( instance.switchList, 'switch', pattern, state.options.maxEntries )
end

function Runtime.Instances.findValue(state, selector, field, kind)

  local values, valueError = kind == 'switch' and Runtime.Instances.switches( state, selector ) or Runtime.Instances.variables( state, selector )
  if not values then return nil, valueError end

  for _, item in ipairs(values) do

    if field == item.id or (type(field) == 'string' and item.name:lower() == field:lower()) then
      return item
    end

  end

  return nil, ('%s not found: %s'):format(kind, tostring(field))
end

-- ///---///--///---///--///---///--///--///---///--///---///--///---///--///--///--///--///--///--///--///--///--///--/// CE STRUCTURES

function Runtime.Structures.addField(structure, name, offset, vartype, child)
  local element = structure.addElement()
  element.Name = name
  element.Offset = offset
  element.Vartype = vartype

  if child then element.ChildStruct = child end
  return element
end

function Runtime.Structures.createLayouts()
  local baseData = createStructure('BaseData')

  Runtime.Structures.addField( baseData, 'vTable', 0, vtPointer )
  Runtime.Structures.addField( baseData, 'ID', PROFILE.baseData.id, vtDword ).DisplayMethod = 'dtSignedInteger'
  Runtime.Structures.addField( baseData, 'Name (__String)', PROFILE.baseData.name, vtPointer )

  local playVariable = createStructure('PlayVariableData')
  Runtime.Structures.addField( playVariable, 'vTable', 0, vtPointer )
  Runtime.Structures.addField( playVariable, 'Value', PROFILE.playVariable.value, vtDouble )
  Runtime.Structures.addField( playVariable, 'Definition', PROFILE.playVariable.definition, vtPointer, baseData )

  local playSwitch = createStructure('PlaySwitchData')
  Runtime.Structures.addField( playSwitch, 'vTable', 0, vtPointer )
  Runtime.Structures.addField( playSwitch, 'Value', PROFILE.playSwitch.value, vtByte )
  Runtime.Structures.addField( playSwitch, 'Definition', PROFILE.playSwitch.definition, vtPointer, baseData )

  local playObject = createStructure('PlayObjectData')
  Runtime.Structures.addField( playObject, 'vTable', 0, vtPointer )
  Runtime.Structures.addField( playObject, 'ID', PROFILE.playObject.id, vtDword )
  Runtime.Structures.addField( playObject, 'ObjectID', PROFILE.playObject.objectId, vtDword )
  Runtime.Structures.addField( playObject, 'SwitchList', PROFILE.playObject.switchList, vtPointer )
  Runtime.Structures.addField( playObject, 'VariableList', PROFILE.playObject.variableList, vtPointer )
  Runtime.Structures.addField( playObject, 'ObjectData', PROFILE.playObject.objectData, vtPointer, baseData )

  local object = createStructure('Object')
  Runtime.Structures.addField( object, 'vTable', 0, vtPointer )
  Runtime.Structures.addField( object, 'ObjectData', PROFILE.object.objectData, vtPointer, baseData )
  Runtime.Structures.addField( object, 'SceneLayer', PROFILE.object.sceneLayer, vtPointer )
  Runtime.Structures.addField( object, 'PlayObjectData', PROFILE.object.playObjectData, vtPointer, playObject )

  return
  {
    baseData = baseData,
    playVariable = playVariable,
    playSwitch = playSwitch,
    playObject = playObject,
    object = object
  }
end

function Runtime.Instances.releaseSnapshot(state)

  for _, snapshot in ipairs( state.snapshots or {} ) do

    if snapshot.address then
      deAlloc( snapshot.address )
    end
  end

  state.snapshots = {}
end

function Runtime.Structures.createInstanceOverview(state)

  local instances, instanceError = Runtime.Instances.list( state )

  if not instances then return nil, nil, instanceError end

  if #instances == 0 then return nil, nil, 'current scene has no live instances' end

  local address = allocateMemory( #instances * 4 )

  if not Runtime.Memory.isPointer(address) then return nil, nil, 'couldnt allocate target-side instance index' end

  for index, instance in ipairs(instances) do
    writePointer( address + (index - 1) * 4, instance.address )
  end

  local snapshot =
  {
    address = address,
    size = #instances * 4,
    instances = instances
  }

  state.snapshots[ #state.snapshots + 1 ] = snapshot
  
  local layouts = Runtime.Structures.createLayouts()
  local overview = createStructure( ('Instances [%d]'):format(#instances) )
  
  overview.beginUpdate()

  for index, instance in ipairs(instances) do

    local name = ('[%04d] %s object=%s instance=%s'):format( index - 1, instance.name, tostring(instance.objectId), tostring(instance.instanceId or '?') )
    
    Runtime.Structures.addField( overview, name, (index - 1) * 4, vtPointer, layouts.object )
  end

  overview.endUpdate()

  return overview, snapshot
end

-- ///---///--///---///--///---///--///--///---///--///---///--///---///--///--///--///--///--///--///--///--///--///--/// DUMPS

function Runtime.Dump.quote(value)

  if value == nil then return 'null' end

  if type(value) == 'number' or type(value) == 'boolean' then
    return tostring(value)
  end

  return ('%q'):format( tostring(value) )
end

function Runtime.Dump.defaultPath(state)
  local executablePath = state.module and state.module.path

  if type(executablePath) ~= 'string' or executablePath == '' then return nil, 'target executable path unavailable' end

  local directory = extractFilePath(executablePath)
  if directory == '' then return nil, 'target executable directory is unavailable' end

  local stem = extractFileNameWithoutExt(executablePath):gsub( '[^%w_.-]', '_' )
  if stem == '' then stem = 'game' end

  return directory .. stem .. '-PGMDumper-Runtime.txt'
end

function Runtime.Dump.runtime(state, path)

  if path ~= nil and (type(path) ~= 'string' or path == '') then return nil, 'output path must be a non-empty string or nil' end

  local pathError
  if not path then path, pathError = Runtime.Dump.defaultPath(state) end
  if not path then return nil, pathError end

  local file, openError = io.open(path, 'wb')
  if not file then return nil, openError end

  local stats =
  {
    objectCount = 0,
    instanceCount = 0,
    variableCount = 0,
    switchCount = 0
  }

  local function line(text)
    file:write( text or '', '\r\n' )
  end

  local ok, writeError = xpcall(
    function()

      line('// PGMDumper runtime snapshot')
      line( ('// module=%s base=0x%08X profile=%s'):format( state.module.name, state.module.address, state.profile.id ) )
      line()

      local objects = Runtime.Project.list( state, 'object' ) or {}
      line( ('project objects [%d]'):format(#objects) )
      line('{')
      
      for _, object in ipairs(objects) do
        line( ('  object %d %s // 0x%08X'):format( object.id or -1, Runtime.Dump.quote(object.name), object.address ) ); stats.objectCount = stats.objectCount + 1
      end

      line('}')

      line()

      local commonVariables = Runtime.Project.commonVariables( state ) or {}

      line( ('common variables [%d]'):format(#commonVariables) ); line('{')
      
      for _, value in ipairs(commonVariables) do
        line( ('  variable %d %s = %s // value=0x%08X'):format( value.id or -1, Runtime.Dump.quote(value.name), Runtime.Dump.quote(value.value), value.valueAddress ) ); stats.variableCount = stats.variableCount + 1
      end
      
      line('}')
      line()

      local commonSwitches = Runtime.Project.commonSwitches( state ) or {}

      line( ('common switches [%d]'):format( #commonSwitches ) ); line('{')

      for _, value in ipairs(commonSwitches) do
        line( ('  switch %d %s = %s // value=0x%08X'):format( value.id or -1, Runtime.Dump.quote(value.name), Runtime.Dump.quote(value.value), value.valueAddress ) ); stats.switchCount = stats.switchCount + 1
      end

      line('}')
      
      line()

      local instances = Runtime.Instances.list(state) or {}

      line( ('instances [%d]'):format(#instances) ); line('{')

      for _, instance in ipairs(instances) do
        stats.instanceCount = stats.instanceCount + 1

        line( ('  instance %s %s // object=%s address=0x%08X layer=%s'):format( tostring(instance.instanceId or '?'), Runtime.Dump.quote(instance.name), tostring(instance.objectId), instance.address, tostring(instance.layerId) ) )
        
        line('  {')
        
        local variables = Runtime.Instances.variables( state, instance ) or {}
        
        for _, value in ipairs(variables) do
          line( ('    variable %d %s = %s // value=0x%08X'):format( value.id or -1, Runtime.Dump.quote(value.name), Runtime.Dump.quote(value.value), value.valueAddress ) ); stats.variableCount = stats.variableCount + 1
        end
        
        local switches = Runtime.Instances.switches( state, instance ) or {}
        
        for _, value in ipairs(switches) do
          line( ('    switch %d %s = %s // value=0x%08X'):format( value.id or -1, Runtime.Dump.quote(value.name), Runtime.Dump.quote(value.value), value.valueAddress ) ); stats.switchCount = stats.switchCount + 1
        end
        
        line('  }')
      end

      line('}')

    end,
    debug.traceback
  )

  file:close()

  if not ok then return nil, writeError end
  
  stats.path = path
  return path, stats
end

Runtime.profile = PROFILE

Runtime.requiredExports = REQUIRED_EXPORTS

Runtime.isPointer = Runtime.Memory.isPointer

return Runtime