fx_version 'cerulean'
game 'gta5'

name 'pvp-combat-hotzones'
author 'openlewa'
description 'Hotzone rounds with immediate leave and no combat-log cash penalty'
version '1.0.0'

lua54 'yes'
use_experimental_fxv2_oal 'yes'

shared_scripts {
    '@ox_lib/init.lua',
    'config.lua'
}

server_scripts {
    '@oxmysql/lib/MySQL.lua',
    'server.lua'
}

dependency 'pvp-zones'
