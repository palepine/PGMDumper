# PGMDumper

A standalone, portable Pixel Game Maker runtime dumper for Cheat Engine

## Install

Copy & merge the `autorun` folder into the root Cheat Engine's directory

When attached to a Pixel Game Maker MV game, `PGMDumper` menu will feature `Init runtime`

## Usage

See [docs/API.md](docs/API.md)

```lua
assert( pgm_initDumper() )

printTable( pgm_listProjectObjects() )
printTable( pgm_listInstances() )
printTable( pgm_listInstanceVariables(100001) ) -- instance ID
```

For distributable tables, register fields by reflected object and field names:

```lua
local watch = assert( pgm_watchObjectFields('Player', {'HP','X','Invincible' } ) )
-- so Player.HP is available
-- local watch = assert( pgm_watchCommonFields({ 'Score' }) )
-- common.Score
-- assert( pgm_unwatchObjectFields('common') )
```

## License
GPL-3.0-or-later. See the header in each source file.