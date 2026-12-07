//! `[[workspaces]]` (and inline `workspaces = [...]`) edits for Settings › Workspaces:
//! display assignments (`monitor`) and switch-triggered app launches (`launch`).

use spaceman::WorkspaceId;
use toml_edit::{ArrayOfTables, InlineTable, Item, Table, TableLike, Value, value};

use super::{
    Doc, Place, push_inline_table, set_table_item, string, table_workspace, workspace_value,
};

impl Doc {
    /// The display a workspace asks for in `[[workspaces]]` or `workspaces = [...]`, if it names one.
    pub fn monitor(&self, workspace: WorkspaceId) -> Option<String> {
        self.workspace_field(workspace, "monitor")
    }

    /// The bundle ID `workspace` launches on switch when closed (`launch = "..."`), if set.
    pub fn launch(&self, workspace: WorkspaceId) -> Option<String> {
        self.workspace_field(workspace, "launch")
    }

    fn workspace_field(&self, workspace: WorkspaceId, key: &str) -> Option<String> {
        match self.doc.get("workspaces")? {
            Item::ArrayOfTables(tables) => tables
                .iter()
                .find(|table| table_workspace(*table) == Some(workspace))
                .and_then(|table| string(table, key)),
            Item::Value(Value::Array(entries)) => entries
                .iter()
                .filter_map(Value::as_inline_table)
                .find(|table| table_workspace(*table) == Some(workspace))
                .and_then(|table| string(table, key)),
            _ => None,
        }
    }

    /// Named workspaces (`A`–`Z`) enabled by `[[rules]]` or `[[workspaces]]` in this file.
    pub fn named_workspaces(&self) -> Vec<WorkspaceId> {
        self.workspaces_with_referenced(std::iter::empty())
            .into_iter()
            .filter(|workspace| workspace.letter().is_some())
            .collect()
    }

    /// `defaults`, followed by any other workspaces referenced in `[[rules]]` or `[[workspaces]]`.
    pub fn workspaces_with_referenced(
        &self,
        defaults: impl IntoIterator<Item = WorkspaceId>,
    ) -> Vec<WorkspaceId> {
        let mut out: Vec<WorkspaceId> = defaults.into_iter().collect();
        let mut extra: Vec<WorkspaceId> = self
            .rules()
            .into_iter()
            .filter_map(|rule| match rule.place {
                Place::Workspace(workspace) => Some(workspace),
                Place::Float | Place::Pin | Place::Tile | Place::Ignore => None,
            })
            .chain(WorkspaceId::all().filter(|workspace| {
                self.monitor(*workspace).is_some() || self.launch(*workspace).is_some()
            }))
            .collect();
        extra.sort();
        for workspace in extra {
            if !out.contains(&workspace) {
                out.push(workspace);
            }
        }
        out
    }

    fn has_workspace_route(&self, workspace: WorkspaceId) -> bool {
        self.rules()
            .into_iter()
            .any(|rule| rule.place == Place::Workspace(workspace))
    }

    /// Sets the display a workspace asks for; `None` clears the override back to the default,
    /// retaining a solely declared named workspace on `"main"` so it stays enabled.
    pub fn set_monitor(&mut self, workspace: WorkspaceId, monitor: Option<&str>) {
        let has_launch = self.launch(workspace).is_some();
        let keep_named =
            workspace.letter().is_some() && !self.has_workspace_route(workspace) && !has_launch;
        self.edit_workspace_field(workspace, "monitor", monitor, has_launch, keep_named);
    }

    /// Sets or clears the bundle ID `workspace` launches on switch when closed.
    pub fn set_launch(&mut self, workspace: WorkspaceId, launch: Option<&str>) {
        let has_monitor = self.monitor(workspace).is_some();
        let keep_named =
            workspace.letter().is_some() && !self.has_workspace_route(workspace) && !has_monitor;
        self.edit_workspace_field(workspace, "launch", launch, has_monitor, keep_named);
    }

    fn edit_workspace_field(
        &mut self,
        workspace: WorkspaceId,
        field: &str,
        next_value: Option<&str>,
        has_other_field: bool,
        keep_named_on_main: bool,
    ) {
        if let Some(Item::Value(Value::Array(entries))) = self.doc.get_mut("workspaces") {
            let found = entries.iter().position(|item| {
                item.as_inline_table()
                    .and_then(|table| table_workspace(table))
                    == Some(workspace)
            });
            let remove_index = match (found, next_value) {
                (Some(index), Some(val)) => {
                    if let Some(table) = entries.get_mut(index).and_then(Value::as_inline_table_mut)
                    {
                        let is_new = !table.contains_key(field);
                        set_table_item(table, field, value(val));
                        if is_new {
                            table.fmt();
                        }
                    }
                    None
                }
                (Some(index), None) if has_other_field => {
                    if let Some(table) = entries.get_mut(index).and_then(Value::as_inline_table_mut)
                    {
                        table.remove(field);
                    }
                    None
                }
                (Some(index), None) if keep_named_on_main => {
                    if let Some(table) = entries.get_mut(index).and_then(Value::as_inline_table_mut)
                    {
                        if field != "monitor" {
                            table.remove(field);
                        }
                        let is_new = !table.contains_key("monitor");
                        set_table_item(table, "monitor", value("main"));
                        if is_new {
                            table.fmt();
                        }
                    }
                    None
                }
                (Some(index), None) => Some(index),
                (None, Some(val)) => {
                    let mut table = InlineTable::new();
                    TableLike::insert(&mut table, "workspace", workspace_value(workspace));
                    table.insert(field, Value::from(val));
                    push_inline_table(entries, table);
                    None
                }
                (None, None) => None,
            };
            if let Some(index) = remove_index {
                self.remove_entry("workspaces", index);
            } else if let Some(Item::Value(Value::Array(entries))) = self.doc.get("workspaces")
                && entries.is_empty()
            {
                self.doc.remove("workspaces");
            }
            return;
        }
        if next_value.is_none()
            && !self
                .doc
                .get("workspaces")
                .is_some_and(Item::is_array_of_tables)
        {
            return;
        }
        if !self
            .doc
            .get("workspaces")
            .is_some_and(Item::is_array_of_tables)
        {
            self.doc.remove("workspaces");
            self.doc
                .insert("workspaces", Item::ArrayOfTables(ArrayOfTables::new()));
        }
        let Some(Item::ArrayOfTables(tables)) = self.doc.get_mut("workspaces") else {
            return;
        };
        let found = tables
            .iter()
            .position(|table| table_workspace(table) == Some(workspace));
        let remove_index = match (found, next_value) {
            (Some(index), Some(val)) => {
                if let Some(table) = tables.get_mut(index) {
                    set_table_item(table, field, value(val));
                }
                None
            }
            (Some(index), None) if has_other_field => {
                if let Some(table) = tables.get_mut(index) {
                    table.remove(field);
                }
                None
            }
            (Some(index), None) if keep_named_on_main => {
                if let Some(table) = tables.get_mut(index) {
                    if field != "monitor" {
                        table.remove(field);
                    }
                    set_table_item(table, "monitor", value("main"));
                }
                None
            }
            (Some(index), None) => Some(index),
            (None, Some(val)) => {
                let mut table = Table::new();
                table.insert("workspace", workspace_value(workspace));
                table.insert(field, value(val));
                tables.push(table);
                None
            }
            (None, None) => None,
        };
        if let Some(index) = remove_index {
            self.remove_entry("workspaces", index);
        } else if let Some(Item::ArrayOfTables(tables)) = self.doc.get("workspaces")
            && tables.is_empty()
        {
            self.doc.remove("workspaces");
        }
    }
}
