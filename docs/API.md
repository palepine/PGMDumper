# API
TODO

## Runtime

- `pgm_initDumper(options)`
> discover and validate the runtime.

- `pgm_getState()`

- `pgm_getStatus()`

- `pgm_getLayout()`

- `pgm_getVersion()`

- `pgm_cleanup()`
> remove symbols, release target snapshots, clear state.

- `pgm_attachToTable()`
> attach/update portable files

## Definitions and runtime data

- `pgm_listProjectObjects(pattern)`

- `pgm_listScenes(pattern)`

- `pgm_listProjectVariables(pattern)`

- `pgm_listProjectSwitches(pattern)`

- `pgm_listPlugins(pattern)`

- `pgm_listDatabases(pattern)`

- `pgm_listCommonVariables(pattern)`

- `pgm_listCommonSwitches(pattern)`

- `pgm_listInstances(pattern)`

- `pgm_listInstanceVariables(selector, pattern)`

- `pgm_listInstanceSwitches(selector, pattern)`

## Lookup and mutation

- `pgm_findInstanceVariable(selector, field)`

- `pgm_findInstanceSwitch(...)`

- `pgm_getInstanceVariableAddress(selector, field)`

- `pgm_findCommonVariable(field)`

- `pgm_findCommonSwitch(field)`

- `pgm_getCommonVariableAddress(field)`

## Monitoring

```lua
local commonWatch = assert( pgm_watchCommonFields( { 'Score', 'Paused' } ) )
-- { name = 'Paused', kind = 'switch' } or kind = 'variable' to specify category
-- common.Score
-- common.Paused

local statsWatch = assert( pgm_watchCommonFields( { 'Score' }, { prefix = 'stats', interval = 100 } ) )
-- stats.Score

local fields =
{
  'HP',
  'X',
  'Invincible'
}

local watch, status = pgm_watchObjectFields( 'Player', fields, { interval = 100 } )

-- assert( pgm_unwatchObjectFields('common') )
-- assert( pgm_unwatchObjectFields('Player') )
```

- `pgm_getObjectFieldWatches()`

- `pgm_unwatchObjectFields(watch)`

- `pgm_getFieldWatches()`

## Dumps and structures

- `pgm_dumpRuntime(path)`
> dump the current objects, variables and switches

- `pgm_openInstanceOverview()`
> create the snapshot in Struct Dissect.