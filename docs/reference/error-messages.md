# Error messages

This page lists the messages of Collection and Compliance Manager with cause and fix. The messages show in the log pane and in the status bar.

## What it does

It maps a message to its cause and to a fix.

## When to use it

Use it when a refresh or a change does not work.

## Requirements

None.

## Messages

| Message | Where | Cause | Fix |
|---|---|---|---|
| `Open Options to configure site code and SMS Provider, then refresh.` | Status bar | The site code or the provider is empty. | Set both in **Options > Connection**. |
| `Refresh: site code and SMS Provider must be set in Options first.` | Log | The same. | The same. |
| `ConfigurationManager module not found.` | Log | The console is not installed on this computer, or `SMS_ADMIN_UI_PATH` does not point to the `bin\i386` folder of the console. | Install the console. If it is installed, set `SMS_ADMIN_UI_PATH` to its `bin\i386` folder and start the tool again. |
| `Refresh failed. See the log file.` and `Refresh failed.` | Log, status bar | The tool could not connect or read. | Open the newest file in the `Logs` folder. It holds the reason. |
| `<Action> failed. See the log file.` | Log | A change or a load did not work. The window shows no raw error text. | Open the newest file in the `Logs` folder. It holds the reason. |
| `Edit Membership: built-in collections are read-only.` | Log | The collection is built-in. | Select a custom collection. |
| `Remove: built-in collection <ID> cannot be deleted.` | Log | The same. | The same. |
| `Add direct member: no device was added for "<name>".` | Log | The name does not match one device, or the lookup failed. | Type the exact device name. |
| `The query is not valid. See the log file.` | Log, WQL Editor | The query has a syntax error. The log file holds the reason. | Correct the query. |
| `The preview failed. See the log file.` | WQL Editor | The site did not run the query. The log file holds the reason. | Correct the query or check the connection. |
| `Catalog path not found:` and `Open Options and set the Catalog Path` | Log, status bar | The catalog path is empty or wrong. | Set the **Catalog Path**. |
| `Deploy needs a site connection -- Refresh first.` | Status bar | No refresh has run. | Select **Refresh**. |
| `Deploy blocked: <n> dependency/dependencies missing:` | Log | A dependency of the catalog entry is missing on the site. | Create the dependency, then open **Deploy...** again. |
| `Deploy: <entry> has schema issues; not deployable.` | Log | The metadata of the entry is not valid. | Correct the metadata. |
| `Deploy: Refused: <reason>` and `Create dependency: Refused: <reason>` | Log | The catalog script is outside the tool folder, or has no pinned hash and no valid signature. | Use a script of the tool, sign it, or run `tools\Update-TrustedScripts.ps1`. |
| `Deploy refused: <reason> Nothing was changed.` | Log | A target collection was not found, or its name is not unique. | Correct the collection name. |
| `Deploy blocked: <n> already exist(s) on the site:` | Log | The configuration items or baselines of the entry are on the site. | Remove them first. |
| `Editor: "<name>" is a <type> setting -- only Registry and Script settings can be edited here.` | Log | The setting type is not editable. | Use the console. |

The image shows a refresh on a computer without the console. The window stays open, the grid stays empty and the log names the cause.

![The refresh with the console missing](../images/console-missing-refresh.png)

## Steps

1. Find the message in the table.
2. Do the fix.
3. Run the action again.

## Limits

- The messages are in English.

## Troubleshooting

See [Troubleshooting](../troubleshooting.md).

## Links

- [Troubleshooting](../troubleshooting.md)
- [Permissions](permissions.md)
