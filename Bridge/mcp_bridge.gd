extends Node

## Runs inside Material Maker as an autoload and lets the MaterialMCP server drive the open window.
##
## Protocol: newline-delimited JSON over loopback TCP.
##   request:  { "token": str, "method": str, "params": {} }
##   response: { "result": {} } or { "error": str }
## The port is picked by the OS. Port and token are published in user://mcp_bridge.json.

const DISCOVERY_FILE : String = "user://mcp_bridge.json"
const PROTOCOL : int = 1
const MAX_REQUEST_BYTES : int = 16*1024*1024
const JOB_TIMEOUT_MS : int = 110*1000
const EXPORT_TIMEOUT_MS : int = 590*1000

const METHODS : PackedStringArray = [
	"status", "select_tab", "new_project", "open_project", "save_project",
	"search_nodes", "describe_node", "get_graph", "edit_graph", "undo", "redo",
	"render_node", "render_preview", "export_material"
]

# Node types built into the loader, i.e. without a .mmg file
const BUILTIN_TYPES : PackedStringArray = [
	"buffer", "image", "text", "iterate_buffer", "meshmap", "sdf", "switch", "export",
	"comment", "comment_line", "debug", "reroute", "portal"
]


class Client:
	var peer : StreamPeerTCP
	var input : PackedByteArray = []
	var output : PackedByteArray = []
	var received : bool = false
	var answered : bool = false


class Job:
	var client : Client
	var method : String
	var params : Dictionary
	var deadline : int


# Handlers return either a result Dictionary or a Failure
class Failure:
	var message : String
	func _init(m : String) -> void:
		message = m


var server : TCPServer = TCPServer.new()
var token : String = Crypto.new().generate_random_bytes(24).hex_encode()
var clients : Array[Client] = []
var jobs : Array[Job] = []
var active_job : Job = null


func _ready() -> void:
	var error : Error = server.listen(0, "127.0.0.1")
	if error != OK:
		push_error("MCP bridge: cannot listen: "+error_string(error))
		set_process(false)
		return
	var file : FileAccess = FileAccess.open(DISCOVERY_FILE, FileAccess.WRITE)
	if file == null:
		push_error("MCP bridge: cannot write "+DISCOVERY_FILE)
		server.stop()
		set_process(false)
		return
	# Restrict the file before the token goes into it (no-op on Windows, where the profile is private)
	if OS.get_name() != "Windows":
		FileAccess.set_unix_permissions(DISCOVERY_FILE, FileAccess.UNIX_READ_OWNER | FileAccess.UNIX_WRITE_OWNER)
	file.store_string(JSON.stringify({ protocol=PROTOCOL, port=server.get_local_port(), token=token, pid=OS.get_process_id() }))
	file.close()
	print("MCP bridge: listening on 127.0.0.1:%d" % server.get_local_port())

func _exit_tree() -> void:
	server.stop()
	# Another instance may have replaced the file since
	var published = JSON.parse_string(FileAccess.get_file_as_string(DISCOVERY_FILE))
	if published is Dictionary and published.get("token") == token:
		DirAccess.remove_absolute(DISCOVERY_FILE)

func _process(_delta : float) -> void:
	while server.is_connection_available():
		var client : Client = Client.new()
		client.peer = server.take_connection()
		clients.append(client)
	for client in clients.duplicate():
		poll_client(client)
	if active_job != null and Time.get_ticks_msec() > active_job.deadline:
		finish(active_job, Failure.new("Material Maker did not finish '%s' in time" % active_job.method))
	# Do not apply work whose client has given up waiting
	jobs = jobs.filter(func(j): return j.client in clients)
	if active_job == null and not jobs.is_empty():
		active_job = jobs.pop_front()
		active_job.deadline = Time.get_ticks_msec() + (EXPORT_TIMEOUT_MS if active_job.method == "export_material" else JOB_TIMEOUT_MS)
		run(active_job)

# Never blocks: a stalled client must not freeze the editor
func poll_client(client : Client) -> void:
	client.peer.poll()
	if client.peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
		clients.erase(client)
		return
	if not client.output.is_empty():
		var sent : Array = client.peer.put_partial_data(client.output)
		if sent[0] != OK:
			clients.erase(client)
			return
		client.output = client.output.slice(sent[1])
	elif client.answered:
		client.peer.disconnect_from_host()
		clients.erase(client)
		return
	var available : int = client.peer.get_available_bytes()
	if available <= 0 or client.received:
		return
	client.input.append_array(client.peer.get_partial_data(available)[1])
	var end : int = client.input.find(10)
	if end != -1:
		client.received = true
		receive(client, client.input.slice(0, end).get_string_from_utf8())
		client.input.clear()
	elif client.input.size() > MAX_REQUEST_BYTES:
		client.peer.disconnect_from_host()
		clients.erase(client)

func receive(client : Client, line : String) -> void:
	var parser : JSON = JSON.new()
	var request = parser.data if parser.parse(line) == OK else null
	# Anything unauthenticated (e.g. a web page probing local ports) is dropped without an answer
	if not request is Dictionary or not request.get("token") is String or request.token != token:
		client.peer.disconnect_from_host()
		clients.erase(client)
		return
	if not str(request.get("method")) in METHODS:
		respond(client, Failure.new("The bridge does not know '%s'; reinstall it with 'MaterialMCP install'" % request.get("method")))
		return
	var job : Job = Job.new()
	job.client = client
	job.method = request.method
	job.params = request.params if request.get("params") is Dictionary else {}
	# Status is answered even while another job runs
	if job.method == "status":
		respond(client, do_status({}) if window_ready() else starting())
	else:
		jobs.append(job)

func window_ready() -> bool:
	return mm_globals.main_window != null and mm_globals.main_window.projects_panel != null

func starting() -> Failure:
	return Failure.new("Material Maker is still starting, try again in a few seconds")

func run(job : Job) -> void:
	var result
	if not window_ready():
		result = starting()
	else:
		result = await call("do_"+job.method, job.params)
	finish(job, result)

func finish(job : Job, result) -> void:
	# A job that timed out has been answered already
	if job != active_job:
		return
	active_job = null
	if result == null:
		result = Failure.new("'%s' failed inside Material Maker, its console has the details" % job.method)
	respond(job.client, result)

func respond(client : Client, result) -> void:
	var response : Dictionary = { error=result.message } if result is Failure else { result=result }
	client.output = (JSON.stringify(response)+"\n").to_utf8_buffer()
	client.answered = true


# Tabs

func tabs() -> Node:
	return mm_globals.main_window.projects_panel.get_projects()

func handle_of(control : Node) -> String:
	# A string, because instance ids do not fit in a JSON number
	return str(control.get_instance_id())

func find_tab(params : Dictionary):
	if params.get("tab") is String:
		for i in tabs().get_tab_count():
			if handle_of(tabs().get_tab(i)) == params.tab:
				return graph_tab(tabs().get_tab(i))
		return Failure.new("Tab '%s' is no longer open, call get_status for the open tabs" % params.tab)
	return graph_tab(tabs().get_current_tab_control())

func graph_tab(control):
	if control is MMGraphEdit and control.top_generator != null:
		return control
	return Failure.new("The tab is not a material graph (painting projects are not supported)")

func show_tab(control : Control) -> void:
	if tabs().get_current_tab_control() != control:
		tabs().set_current_tab(control.get_index())

func tab_info(control : Node) -> Dictionary:
	var path = control.get("save_path")
	return {
		tab=handle_of(control),
		path=path if path is String else "",
		unsaved_changes=control.get("need_save") == true,
		current=tabs().get_current_tab_control() == control,
		kind="material" if control is MMGraphEdit else "painting"
	}

func do_status(_params : Dictionary):
	var open_tabs : Array = []
	for i in tabs().get_tab_count():
		open_tabs.append(tab_info(tabs().get_tab(i)))
	return {
		version=str(ProjectSettings.get_setting("application/config/actual_release")),
		tabs=open_tabs,
		pending_renders=mm_deps.get_render_queue_size(),
		busy_with=active_job.method if active_job != null else ""
	}

func do_select_tab(params : Dictionary):
	var graph_edit = find_tab(params)
	if graph_edit is Failure:
		return graph_edit
	show_tab(graph_edit)
	return tab_info(graph_edit)

func do_new_project(_params : Dictionary):
	mm_globals.main_window.new_material()
	await get_tree().process_frame
	return tab_info(tabs().get_current_tab_control())

func do_open_project(params : Dictionary):
	var path : String = str(params.get("path", "")).replace("\\", "/")
	if not path.is_absolute_path() or path.get_extension() != "ptex":
		return Failure.new("Pass the absolute path of a .ptex file")
	if not FileAccess.file_exists(path):
		return Failure.new("There is no file "+path)
	for i in tabs().get_tab_count():
		var control : Control = tabs().get_tab(i)
		if control.get("save_path") == path:
			show_tab(control)
			return tab_info(control)
	# Material Maker reports both of these in dialogs, which would leave the agent waiting
	if FileAccess.file_exists(path+".mmcr"):
		return Failure.new("There is a crash recovery file for this project. Ask the user to open it in Material Maker and choose which version to keep.")
	if not JSON.parse_string(FileAccess.get_file_as_string(path)) is Dictionary:
		return Failure.new(path+" is not a valid Material Maker project")
	# This can replace the project of an empty tab
	await wait_for_renders()
	if not await mm_globals.main_window.do_load_project(path):
		return Failure.new("Material Maker could not load "+path)
	return tab_info(tabs().get_current_tab_control())

func do_save_project(params : Dictionary):
	var graph_edit = find_tab(params)
	if graph_edit is Failure:
		return graph_edit
	var path : String = str(params.path).replace("\\", "/") if params.get("path") is String else graph_edit.save_path
	if path == "":
		return Failure.new("The project was never saved, pass a path")
	if not path.is_absolute_path() or path.get_extension() != "ptex":
		return Failure.new("Pass the absolute path of a .ptex file")
	if path != graph_edit.save_path and FileAccess.file_exists(path) and params.get("overwrite") != true:
		return Failure.new(path+" already exists, pass overwrite to replace it")
	if not DirAccess.dir_exists_absolute(path.get_base_dir()):
		return Failure.new("There is no folder "+path.get_base_dir())
	if not await graph_edit.save_file(path):
		return Failure.new("Material Maker could not save "+path)
	mm_globals.main_window.add_recent(path)
	return tab_info(graph_edit)


# Node library

func do_search_nodes(params : Dictionary):
	var limit : int = int(params.get("limit", 50))
	var found : Array = mm_globals.main_window.node_library_manager.get_items(str(params.get("query", "")))
	found.sort_custom(func(a, b): return a.quality > b.quality)
	var items : Array = []
	for i in found.slice(0, limit):
		items.append({ item=i.name, type=i.item.get("type", "graph") })
	return { total=found.size(), items=items }

# Data to create a node from a library item ('Noise/Perlin') or a node type ('perlin')
func node_data(node : String):
	var item = mm_globals.main_window.node_library_manager.get_item(node)
	if item != null:
		var data : Dictionary = item.item.duplicate(true)
		for key in [ "tree_item", "display_name", "icon", "icon_data", "library_index" ]:
			data.erase(key)
		return data
	# No 'website:' types: those would download code
	if node in BUILTIN_TYPES or mm_loader.predefined_generators.has(node):
		return { type=node, parameters={} }
	return Failure.new("There is no node or library item '%s', use search_nodes" % node)

func do_describe_node(params : Dictionary):
	var generator : MMGenBase
	var detached : bool = params.get("name") is String
	if detached:
		detached = false
		var graph_edit = find_tab(params)
		if graph_edit is Failure:
			return graph_edit
		var graph = find_graph(graph_edit, params)
		if graph is Failure:
			return graph
		generator = child(graph, params.name)
		if generator == null:
			return Failure.new("There is no node '%s'" % params.name)
	else:
		detached = true
		var data = node_data(str(params.get("node", "")))
		if data is Failure:
			return data
		generator = await mm_loader.create_gen(data)
		if generator == null:
			return Failure.new("Material Maker cannot create '%s' on its own" % params.get("node"))
	var parameters : Array = []
	for d in generator.get_parameter_defs():
		var parameter : Dictionary = {}
		for key in [ "name", "label", "shortdesc", "longdesc", "type", "min", "max", "step", "first", "last", "default" ]:
			if d.has(key) and not (d[key] is String and d[key] == ""):
				parameter[key] = MMType.serialize_value(d[key])
		if d.get("values") is Array:
			parameter.values = d.values.map(func(v): return v.name if v is Dictionary else v)
		if not detached:
			parameter.value = MMType.serialize_value(generator.get_parameter(d.name))
		parameters.append(parameter)
	var result : Dictionary = {
		type=type_of(generator),
		title=generator.get_type_name(),
		description=generator.get_description(),
		parameters=parameters,
		inputs=ports(generator.get_input_defs()),
		outputs=ports(generator.get_output_defs(true))
	}
	if generator is MMGenShader and generator.is_generic():
		result.generic_size = generator.generic_size
	if detached:
		free_detached(generator)
	return result

func ports(defs : Array) -> Array:
	var result : Array = []
	for i in defs.size():
		var port : Dictionary = { port=i, type=defs[i].get("type", "") }
		for key in [ "name", "label", "shortdesc", "longdesc" ]:
			if defs[i].get(key, "") != "":
				port[key] = defs[i][key]
		result.append(port)
	return result

func free_detached(generator : Node) -> void:
	var stack : Array = [ generator ]
	while not stack.is_empty():
		var node : Node = stack.pop_back()
		stack.append_array(node.get_children())
		mm_deps.delete_buffers_from_object(node)
	generator.free()


# Reading graphs

func type_of(generator : MMGenBase) -> String:
	return str(generator.model) if generator.model != null else generator.get_type()

func find_graph(graph_edit : MMGraphEdit, params : Dictionary):
	if not params.get("graph") is String:
		return graph_edit.generator
	var graph = graph_edit.get_node_from_hier_name(params.graph)
	if graph is MMGenGraph:
		return graph
	return Failure.new("There is no subgraph '%s'" % params.graph)

func child(graph : MMGenGraph, node_name : String) -> MMGenBase:
	for c in graph.get_children():
		if c is MMGenBase and str(c.name) == node_name:
			return c
	return null

# Numbers become floats, so that values from files, JSON and code compare equal
func normalized(value):
	return JSON.parse_string(JSON.stringify(MMType.serialize_value(value)))

func do_get_graph(params : Dictionary):
	var graph_edit = find_tab(params)
	if graph_edit is Failure:
		return graph_edit
	var graph = find_graph(graph_edit, params)
	if graph is Failure:
		return graph
	var nodes : Array = []
	for g in graph.get_children():
		if not g is MMGenBase:
			continue
		var node : Dictionary = { name=str(g.name), type=type_of(g), x=g.position.x, y=g.position.y }
		var changed : Dictionary = {}
		for d in g.get_parameter_defs():
			var value = normalized(g.get_parameter(d.name))
			if not d.has("default") or value != normalized(d.default):
				changed[d.name] = value
		if not changed.is_empty():
			node.parameters = changed
		if g is MMGenGraph:
			node.label = g.label
			node.subgraph = str(g.name) if graph == graph_edit.top_generator else graph.get_hier_name()+"/"+str(g.name)
		elif g is MMGenComment:
			node.title = g.title
			node.text = g.text
		nodes.append(node)
	var connections : Array = []
	for c in graph.connections:
		connections.append({ from=str(c.from), from_port=int(c.from_port), to=str(c.to), to_port=int(c.to_port) })
	var result : Dictionary = tab_info(graph_edit)
	result.graph = graph.get_hier_name()
	result.nodes = nodes
	result.connections = connections
	var material = graph_edit.get_material_node()
	if material != null:
		result.export_targets = material.get_export_profiles()
	return result


# Editing. A call is one undo step, and all or nothing.

func do_edit_graph(params : Dictionary):
	var graph_edit = find_tab(params)
	if graph_edit is Failure:
		return graph_edit
	var graph = find_graph(graph_edit, params)
	if graph is Failure:
		return graph
	var edits = params.get("edits")
	if not edits is Array or edits.is_empty():
		return Failure.new("Pass at least one edit")
	# The editor can only edit the graph it shows
	show_tab(graph_edit)
	if graph != graph_edit.generator:
		graph_edit.edit_subgraph(graph)
	var undoredo = graph_edit.undoredo
	var first_step : int = undoredo.step
	var names : Dictionary = {}
	var results : Array = []
	var failure : Failure = null
	undoredo.start_group()
	for i in edits.size():
		var result = await apply_edit(graph_edit, edits[i], names) if edits[i] is Dictionary else Failure.new("not an object")
		if result == null:
			result = Failure.new("internal error, Material Maker's console has the details")
		if result is Failure:
			failure = Failure.new("Edit %d (%s) failed, so none of the edits were applied: %s" % [ i, edits[i].get("op", "") if edits[i] is Dictionary else "", result.message ])
			break
		results.append(result)
	undoredo.end_group()
	if failure != null:
		if undoredo.step > first_step:
			await wait_for_renders()
			undoredo.undo()
			undoredo.stack.resize(undoredo.step)
			mm_globals.main_window.update_menus()
		return failure
	graph_edit.send_changed_signal()
	return { tab=handle_of(graph_edit), results=results }

func apply_edit(graph_edit : MMGraphEdit, edit : Dictionary, names : Dictionary):
	var graph : MMGenGraph = graph_edit.generator
	var path : String = graph.get_hier_name()
	match edit.get("op"):
		"add":
			var data = node_data(str(edit.get("type", "")))
			if data is Failure:
				return data
			if edit.get("name") is String:
				data.name = edit.name
			for key in [ "title", "text" ]:
				if edit.get(key) is String:
					data[key] = edit[key]
			var created : Array = await graph_edit.create_nodes(data, add_position(graph, edit))
			if created.is_empty():
				return Failure.new("Material Maker refused to create '%s'" % edit.type)
			var created_names : Array = created.map(func(n): return str(n.generator.name))
			if edit.get("name") is String:
				names[edit.name] = created_names[0]
			var set_result = set_values(graph_edit, created[0].generator, edit)
			if set_result is Failure:
				return set_result
			return { created=created_names }
		"remove":
			var g = resolve(graph, edit, "name", names)
			if g is Failure:
				return g
			if not g.can_be_deleted():
				return Failure.new("'%s' cannot be deleted" % g.name)
			var removed : String = str(g.name)
			await wait_for_renders()
			if not is_instance_valid(g):
				return { removed=removed }
			graph_edit.remove_node(graph_edit.get_node(NodePath("node_"+removed)))
			return { removed=removed }
		"set":
			var g = resolve(graph, edit, "name", names)
			if g is Failure:
				return g
			return set_values(graph_edit, g, edit)
		"move":
			var g = resolve(graph, edit, "name", names)
			if g is Failure:
				return g
			var target : Vector2 = Vector2(number(edit, "x", g.position.x), number(edit, "y", g.position.y))
			perform(graph_edit, "Move nodes",
				{ type="move_generators", parent=path, positions={ str(g.name): g.position } },
				{ type="move_generators", parent=path, positions={ str(g.name): target } })
			return { moved=str(g.name) }
		"connect", "disconnect":
			var from = resolve(graph, edit, "from", names)
			if from is Failure:
				return from
			var to = resolve(graph, edit, "to", names)
			if to is Failure:
				return to
			var from_port : int = int(number(edit, "from_port", 0))
			var to_port : int = int(number(edit, "to_port", 0))
			if from_port < 0 or from_port >= from.get_output_defs().size():
				return Failure.new("'%s' has %d outputs, there is no output %d" % [ from.name, from.get_output_defs().size(), from_port ])
			if to_port < 0 or to_port >= to.get_input_defs().size():
				return Failure.new("'%s' has %d inputs, there is no input %d" % [ to.name, to.get_input_defs().size(), to_port ])
			var description : String = "%s:%d -> %s:%d" % [ from.name, from_port, to.name, to_port ]
			var connected : bool = is_connected_to(graph, from, from_port, to, to_port)
			if edit.op == "connect":
				if not connected:
					graph_edit.on_connect_node("node_"+from.name, from_port, "node_"+to.name, to_port)
					if not is_connected_to(graph, from, from_port, to, to_port):
						return Failure.new(description+" would create a loop")
				return { connected=description }
			if not connected:
				return Failure.new("There is no connection "+description)
			graph_edit.on_disconnect_node("node_"+from.name, from_port, "node_"+to.name, to_port)
			return { disconnected=description }
	return Failure.new("unknown op, use add, remove, set, move, connect or disconnect")

func perform(graph_edit : MMGraphEdit, action : String, undo : Dictionary, redo : Dictionary) -> void:
	graph_edit.undoredo_command(redo)
	graph_edit.undoredo.add(action, [ undo ], [ redo ])

func number(edit : Dictionary, key : String, default : float) -> float:
	return float(edit[key]) if edit.get(key) is float or edit.get(key) is int else default

func resolve(graph : MMGenGraph, edit : Dictionary, key : String, names : Dictionary):
	var node_name : String = str(edit.get(key, ""))
	var g : MMGenBase = child(graph, names.get(node_name, node_name))
	return g if g != null else Failure.new("There is no node '%s'" % node_name)

func is_connected_to(graph : MMGenGraph, from : MMGenBase, from_port : int, to : MMGenBase, to_port : int) -> bool:
	return graph.connections.any(func(c): return str(c.from) == str(from.name) and int(c.from_port) == from_port and str(c.to) == str(to.name) and int(c.to_port) == to_port)

# Without a position, new nodes go left of the graph, since graphs flow right into the material
func add_position(graph : MMGenGraph, edit : Dictionary) -> Vector2:
	var free : Vector2 = Vector2.ZERO
	var first : bool = true
	for g in graph.get_children():
		if g is MMGenBase and (first or g.position.x-300 < free.x):
			free = Vector2(g.position.x-300, g.position.y)
			first = false
	return Vector2(number(edit, "x", free.x), number(edit, "y", free.y))

func set_values(graph_edit : MMGraphEdit, g : MMGenBase, edit : Dictionary):
	var path : String = g.get_hier_name()
	if edit.get("generic_size") is float:
		var size : int = int(edit.generic_size)
		if not g is MMGenShader or not g.is_generic():
			return Failure.new("'%s' does not have a variable number of inputs" % g.name)
		if size < g.generic_size or size > 32:
			return Failure.new("generic_size can only grow, from %d up to 32" % g.generic_size)
		perform(graph_edit, "Set generic size",
			{ type="setgenericsize", node=path, size=g.generic_size },
			{ type="setgenericsize", node=path, size=size })
	var before : Dictionary = {}
	var after : Dictionary = {}
	if edit.get("parameters") is Dictionary:
		for p in edit.parameters:
			var def : Dictionary = g.get_parameter_def(p)
			if def.is_empty():
				return Failure.new("'%s' has no parameter '%s', it has: %s" % [ g.name, p, ", ".join(g.get_parameter_defs().map(func(d): return d.name)) ])
			var value = parameter_value(g, def, edit.parameters[p])
			if value is Failure:
				return value
			before[p] = MMType.serialize_value(g.get_parameter(p))
			after[p] = value
	if not after.is_empty():
		perform(graph_edit, "Set parameters values",
			{ type="setparams", node=path, params=before },
			{ type="setparams", node=path, params=after })
	return { node=str(g.name), parameters=after }

# Checks a value from JSON, since Material Maker itself trusts them, and returns its serialized form
func parameter_value(g : MMGenBase, def : Dictionary, value):
	var problem : String = "parameter '%s' of '%s' " % [ def.name, g.name ]
	match def.get("type"):
		"float":
			if value is float or (value is String and g.accept_float_expressions()):
				return value
			return Failure.new(problem+"takes a number")
		"size":
			if value is float and value >= def.get("first", 0) and value <= def.get("last", 13):
				return value
			return Failure.new(problem+"takes the exponent of the size (10 is 1024 pixels), from %d to %d" % [ def.get("first", 0), def.get("last", 13) ])
		"boolean":
			return value if value is bool else Failure.new(problem+"takes true or false")
		"enum":
			var options : Array = def.get("values", []).map(func(v): return str(v.name))
			if value is String and value in options:
				return options.find(value)
			if value is float and value >= 0 and value < options.size():
				return int(value)
			return Failure.new(problem+"takes one of: "+", ".join(options))
		"color":
			if value is String and Color.html_is_valid(value):
				return MMType.serialize_value(Color.html(value))
			if value is Dictionary and has_numbers(value, [ "r", "g", "b" ]):
				return { type="Color", r=value.r, g=value.g, b=value.b, a=number(value, "a", 1.0) }
			return Failure.new(problem+"takes a color such as \"#ff8000\"")
		"gradient":
			if value is Dictionary and value.get("points") is Array and not value.points.is_empty():
				var points : Array = []
				for p in value.points:
					if p is Dictionary and p.get("pos") is float and p.get("color") is String and Color.html_is_valid(p.color):
						var c : Color = Color.html(p.color)
						points.append({ pos=p.pos, r=c.r, g=c.g, b=c.b, a=c.a })
					elif p is Dictionary and has_numbers(p, [ "pos", "r", "g", "b" ]):
						points.append({ pos=p.pos, r=p.r, g=p.g, b=p.b, a=number(p, "a", 1.0) })
					else:
						points.clear()
						break
				if not points.is_empty():
					return { type="Gradient", interpolation=int(number(value, "interpolation", 1)), points=points }
			return Failure.new(problem+"takes {\"interpolation\": 1, \"points\": [{\"pos\": 0, \"color\": \"#000000\"}, {\"pos\": 1, \"color\": \"#ffffff\"}]}")
	# Curves, polygons, splines...: the serialized form has the same shape as the current value
	var current = normalized(g.get_parameter(def.name))
	if typeof(current) != typeof(value) or (value is Dictionary and (value.get("type") != current.get("type") or not value.has_all(current.keys()))):
		return Failure.new(problem+"takes a value shaped like its current one: "+JSON.stringify(current))
	return value

func has_numbers(d : Dictionary, keys : Array) -> bool:
	return keys.all(func(k): return d.get(k) is float)

func do_undo(params : Dictionary):
	return await step_history(params, "undo")

func do_redo(params : Dictionary):
	return await step_history(params, "redo")

func step_history(params : Dictionary, direction : String):
	var graph_edit = find_tab(params)
	if graph_edit is Failure:
		return graph_edit
	var undoredo = graph_edit.undoredo
	await wait_for_renders()
	if not undoredo.call("can_"+direction):
		return Failure.new("There is nothing to "+direction)
	var action : String = undoredo.stack[undoredo.step-1 if direction == "undo" else undoredo.step].name
	undoredo.call(direction)
	graph_edit.send_changed_signal()
	return { action=action, can_undo=undoredo.can_undo(), can_redo=undoredo.can_redo() }


# Images and export

# Returns how many buffers are still not rendered. Buffers whose shader failed never are.
# Also call this before freeing nodes: Material Maker 1.8's update loop waits forever for a node that is freed
# while it renders, and then nothing renders anymore.
func wait_for_renders() -> int:
	for i in 3:
		await get_tree().process_frame
	var pending : int = mm_deps.get_render_queue_size()
	var last_progress : int = Time.get_ticks_msec()
	var last_render : int = last_progress
	while (pending > 0 or mm_deps.updating) and Time.get_ticks_msec()-last_progress < 10000:
		if mm_renderer.rendering_thread_working:
			last_render = Time.get_ticks_msec()
			last_progress = last_render
		elif mm_deps.updating and Time.get_ticks_msec()-last_render > 2000:
			restart_update_loop()
			last_render = Time.get_ticks_msec()
		else:
			mm_deps.update()
		await get_tree().process_frame
		var now_pending : int = mm_deps.get_render_queue_size()
		if now_pending != pending:
			last_progress = Time.get_ticks_msec()
			pending = now_pending
	return pending

# For when that already happened, e.g. because the user deleted a node at the wrong moment
func restart_update_loop() -> void:
	push_warning("MCP bridge: Material Maker's update loop is stuck, restarting it")
	for b in mm_deps.buffers.values():
		if b.status == b.Updating or b.status == b.UpdatingInvalidated:
			b.status = b.Invalidated
	mm_deps.updating = false
	mm_deps.update_scheduled = false
	mm_deps.update()

func image_result(image : Image, pending : int):
	if image == null or image.is_empty():
		return Failure.new("Material Maker returned no image, its console has the details")
	if image.is_compressed():
		image.decompress()
	image.convert(Image.FORMAT_RGBA8)
	return { png=Marshalls.raw_to_base64(image.save_png_to_buffer()), width=image.get_width(), height=image.get_height(), pending_renders=pending }

func do_render_node(params : Dictionary):
	var graph_edit = find_tab(params)
	if graph_edit is Failure:
		return graph_edit
	var graph = find_graph(graph_edit, params)
	if graph is Failure:
		return graph
	var g : MMGenBase = child(graph, str(params.get("name", "")))
	if g == null:
		return Failure.new("There is no node '%s'" % params.get("name"))
	var output : int = int(params.get("output", 0))
	var output_count : int = g.get_output_defs(true).size()
	if output < 0 or output >= output_count:
		return Failure.new("'%s' has %d outputs, there is no output %d" % [ g.name, output_count, output ])
	var size : int = clampi(int(params.get("size", 512)), 16, 2048)
	var pending : int = await wait_for_renders()
	# The user may have deleted it while we waited
	if not is_instance_valid(g):
		return Failure.new("The node was deleted")
	return image_result(await g.render_output(output, Vector2i(size, size)), pending)

func do_render_preview(params : Dictionary):
	var graph_edit = find_tab(params)
	if graph_edit is Failure:
		return graph_edit
	show_tab(graph_edit)
	var panel = mm_globals.main_window.preview_3d
	if panel == null or not panel.is_visible_in_tree():
		return Failure.new("The 3D preview panel is hidden, ask the user to show it (View > Panels)")
	var pending : int = await wait_for_renders()
	# Material parameters reach the viewport a few frames after the last buffer
	for i in 5:
		await get_tree().process_frame
	return image_result(panel.get_node("MaterialPreview").get_texture().get_image(), pending)

func do_export_material(params : Dictionary):
	var graph_edit = find_tab(params)
	if graph_edit is Failure:
		return graph_edit
	var material = graph_edit.get_material_node()
	if material == null:
		return Failure.new("The project has no material node")
	var prefix : String = str(params.get("path_prefix", "")).replace("\\", "/")
	if not prefix.is_absolute_path() or prefix.get_file() == "":
		return Failure.new("Pass an absolute path prefix, e.g. /home/me/textures/rock")
	var target : String = str(params.get("target", ""))
	if not target in material.get_export_profiles():
		return Failure.new("There is no export target '%s', use one of: %s" % [ target, ", ".join(material.get_export_profiles()) ])
	var size : int = int(params.get("size", 0))
	if size != 0 and (size < 16 or size > 8192):
		return Failure.new("size must be between 16 and 8192")
	var directory : String = prefix.get_base_dir()
	if DirAccess.make_dir_recursive_absolute(directory) != OK:
		return Failure.new("Cannot create the folder "+directory)
	var before : Dictionary = snapshot(directory)
	var started : int = int(Time.get_unix_time_from_system())
	var pending : int = await wait_for_renders()
	# command_line = true: no dialogs. Files the target marks as user-editable are kept if they exist.
	await material.export_material(prefix, target, size, true)
	var stack : Array = [ graph_edit.top_generator ]
	while not stack.is_empty():
		var g : Node = stack.pop_back()
		stack.append_array(g.get_children())
		if g is MMGenExport:
			await g.export_material(prefix, target, size, true)
	var after : Dictionary = snapshot(directory)
	var files : Array = []
	for f in after:
		if not before.has(f) or after[f] >= started:
			files.append(directory.path_join(f))
	if files.is_empty():
		return Failure.new("Nothing was written to "+directory)
	return { files=files, pending_renders=pending }

func snapshot(directory : String) -> Dictionary:
	var result : Dictionary = {}
	for f in DirAccess.get_files_at(directory):
		result[f] = FileAccess.get_modified_time(directory.path_join(f))
	return result
