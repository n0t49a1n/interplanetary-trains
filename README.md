# Cybersyn2 Interplanetary Trains Plugin

Requires Factorio 2.1.12 or later, Space Exploration, and Cybersyn 2 version 0.6.1 or later.

The charge bar beneath each portal changes from red at low charge through yellow at half charge to green at full charge. A full bar represents one jump. The animated opening fades from invisible at empty to fully opaque at full charge. Wire either portal with red or green circuit wire to read the Portal power signal (0-100 percent). An empty portal contributes zero, which Factorio displays as an absent signal.

Connect both portal stops to their local electric grids. Each end spends one full charge per jump. At full grid power, Cheap draws 20 MW for 5 seconds (100 MJ), Normal draws 30 MW for 10 seconds (300 MJ), and Expensive draws 100 MW for 10 seconds (1 GJ). Normal is the startup default. Expensive doubles each portal recipe ingredient.

## Setup between two planets

1. Place an OUT and an IN portal on each planet, with connected rails.
2. Set up a Cybersyn 2 provider on the source planet and a requester on the destination planet.
3. Add the train to a Cybersyn 2 train group with a single depot stop on its home surface.
4. Provide straight arrival track with enough clear space for the entire train and an onward route to its destination. Departure and arrival portals may face different compass directions; the train rotates to match the arrival portal, including east-to-north transfers.

IPT assigns surfaces with both connected portal roles to the Interplanetery Train Portals
topology. Leave the train group and stops on their default topology to use this automatic
assignment. IPT routes cross-surface delivery legs and returns trains to their home surface.
Use a depot name with a single reachable stop on the home surface.

## Multiple portals and train limits

For shared staging, place ordinary train stops named `IPT Staging` on a departure surface.
Give each stop a train limit that matches its available track spaces. The staging tracks
need an onward rail path to the OUT portals. When a portal route is temporarily blocked,
IPT can park a train at a reachable staging stop. It assigns an OUT once both ends have
a free, charged portal and the assigned pickup has room.

Every IN and OUT portal has one slot. Placement, upgrade and periodic refresh set its limit to 1 and disable circuit control of the limit. Pickup and drop-off station limits remain player-controlled.

When several OUT or IN portals have room, IPT prefers the one least recently used for that role.
For equally used stations it chooses the nearest, then the lowest station ID. A train already
assigned an eligible OUT keeps its route. IPT checks the route to each candidate OUT and checks that the landed train can reach the exact onward stop before completing the transfer.

Incoming transfers reserve a slot in the IN station's train count until every arriving carriage has
cleared its original arrival area. If all IN stations are full, the train waits at its OUT station and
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
