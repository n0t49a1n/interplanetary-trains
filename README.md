# Interplanetary Trains

Requires Factorio 2.1.12 or later and Cybersyn 2 version 0.6.1 or later. Space Age and
Space Exploration 0.7.0 or later are optional. With neither enabled, portals can
connect surfaces added by a scenario or another mod.

The charge bar beneath each portal changes from red at low charge through yellow at half charge to green at full charge. A full bar represents one jump. The animated opening fades from invisible at empty to fully opaque at full charge. Wire either portal with red or green circuit wire to read the Portal power signal (0-100 percent). An empty portal contributes zero, which Factorio displays as an absent signal.

Connect both portal stops to their local electric grids. Each end spends one full charge per jump. At full grid power, Cheap draws 20 MW for 5 seconds (100 MJ), Normal draws 30 MW for 10 seconds (300 MJ), and Expensive draws 100 MW for 10 seconds (1 GJ). Normal is the startup default. Expensive doubles each portal recipe ingredient.

## Setup between two planets

1. Place an OUT and an IN portal on each planet, with connected rails.
2. Set up a Cybersyn 2 provider on the source planet and a requester on the destination planet.
3. Add the train to a Cybersyn 2 train group with a single depot stop on its home surface.
4. Provide straight arrival track with enough clear space for the entire train and an onward route to its destination. Departure and arrival portals may face different compass directions; the train rotates to match the arrival portal, including east-to-north transfers.

IPT assigns surfaces with both connected portal roles to the Interplanetary Trains
topology. Leave the train group and stops on their default topology to use this automatic
assignment. IPT routes cross-surface delivery legs and returns trains to their home surface.
Use a depot name with a single reachable stop on the home surface.

## Multiple portals and train limits

IPT can move an unoccupied Cybersyn 2 train into an off-map cache when its destination
is blocked. This frees the OUT lane while retaining the rolling stock and its delivery.
IPT charges the OUT on entry to the cache and the IN when the train lands. The cache
has 32 lanes shared across the save. Trains with riders and trains that cannot fit in
the cache wait on their departure tracks.

Every IN and OUT portal has one slot. Placement, upgrade and periodic refresh set its limit to 1 and disable circuit control of the limit. Pickup and drop-off station limits remain player-controlled.

When several OUT or IN portals have room, IPT prefers the one least recently used for that role.
For equally used stations it chooses the nearest, then the lowest station ID. A train already
assigned an eligible OUT keeps its route. IPT checks the route to each candidate OUT and checks that the landed train can reach the exact onward stop before completing the transfer.

Incoming transfers reserve a slot in the IN station's train count until every arriving carriage has
cleared its original arrival area. If all IN stations are full, the train waits and
retries automatically. If a selected IN track cannot fit the train, IPT tries another available IN.
Each arrival still needs enough clear track for the complete train.

## Diagnostics

- `/ipt-status`: show portal and Cybersyn integration status.
- `/ipt-test`: check portal setup and transfer readiness.

## Logging and chat

In **Settings > Mod settings > Startup**, choose **IPT file log level** for `factorio-current.log`.
In **Settings > Mod settings > Per player**, choose **IPT chat message level** for your own chat.
Both offer Off, Errors, Warnings, Info, and Debug; the default is Warnings.
Each level includes messages from the more severe levels. Info includes successful transfers;
Debug includes train surfaces, coordinates, current stations, and the reasons a departure portal is waiting. Chat preferences take effect during play.

Diagnostic commands still reply directly when you run them,
even with automatic chat messages turned off.

At Debug file level, the log includes transfer timing and placement attempts.
