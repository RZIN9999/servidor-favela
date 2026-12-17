extends RefCounted
## Servidor de salas (máximo 8 por sala).
## Usado pelo celular de quem cria a sala no Wi-Fi e pelo servidor de internet.

const MAX_JOGADORES := 8
const PORTA := 8910
const TAM_ESTADO := 13      # mínimo; o cliente manda 15 (inclui giro do carretel e linha)
const TAM_ESTADO_MAX := 15
const TAM_PIPA := 34         # pacote da pipa (ver pipeiros.gd: estado_kite)
const VERSAO := 8            # sobe quando o protocolo muda: quem tem versão diferente não entra (e recebe o aviso)
const TAM_PN_MAX := 645       # pipeiros do dono: 43 números por pipeiro (até 15 pipeiros)
const TAM_MO_MAX := 420       # moradores do dono: 7 números por morador (até 60)
const MSG_POR_SEG := 80.0    # o jogo manda ~16 mensagens/s; acima disso é abuso
const MSG_RAJADA := 120.0     # tolera rajada (app voltando do segundo plano manda tudo de uma vez)
const ABUSO_MAX := 300       # mensagens descartadas em 5 s até o jogador ser expulso

var sala_unica := false      # true no Wi-Fi: todo mundo entra na mesma sala
var _tcp := TCPServer.new()
var _gente := {}             # id -> {ws, sala, nome, slot, visto}
var _salas := {}             # código -> [ids] (o primeiro é o dono)
var _prox := 1
var _ultimo := 0


func iniciar(porta: int = PORTA) -> int:
	return _tcp.listen(porta)


func parar() -> void:
	for id in _gente:
		var ws: WebSocketPeer = _gente[id].ws
		ws.close(1000, "sala fechada")
		ws.poll()
	_gente.clear()
	_salas.clear()
	_tcp.stop()


func processar() -> void:
	var agora := Time.get_ticks_msec()
	if agora - _ultimo > 2000:      # o app ficou em segundo plano: não derruba todo mundo
		for id in _gente:
			_gente[id].visto = agora
	_ultimo = agora
	while _tcp.is_connection_available():
		var tcp := _tcp.take_connection()
		tcp.set_no_delay(true)
		var ws := WebSocketPeer.new()
		if _gente.size() < 200 and ws.accept_stream(tcp) == OK:
			_gente[_prox] = {"ws": ws, "sala": "", "nome": "", "slot": -1, "visto": agora, "uid": 0,
				"tokens": MSG_RAJADA, "t_tok": agora, "abuso": 0, "t_abuso": agora, "expulso": false}
			_prox += 1
	for id in _gente.keys():
		if not _gente.has(id):
			continue   # saiu no meio da rodada (ex.: o mesmo jogador reconectando)
		var g: Dictionary = _gente[id]
		var ws: WebSocketPeer = g.ws
		ws.poll()
		while ws.get_ready_state() == WebSocketPeer.STATE_OPEN and ws.get_available_packet_count() > 0:
			var dados := ws.get_packet()
			if dados.size() <= 4096:
				_receber(id, dados)
		var limite: int = 15000 if g.sala != "" else 8000
		if bool(g.expulso) or ws.get_ready_state() == WebSocketPeer.STATE_CLOSED or agora - int(g.visto) > limite:
			_remover(id)


## Balde de fichas por jogador: gasta uma ficha por mensagem. Sem ficha a mensagem é jogada fora,
## e quem continua inundando o servidor é expulso (protege o servidor e o celular de quem criou a sala).
func _pode(g: Dictionary) -> bool:
	var agora := Time.get_ticks_msec()
	var dt := float(agora - int(g.t_tok)) / 1000.0
	g.t_tok = agora
	g.tokens = minf(MSG_RAJADA, float(g.tokens) + dt * MSG_POR_SEG)
	if float(g.tokens) >= 1.0:
		g.tokens = float(g.tokens) - 1.0
		return true
	if agora - int(g.t_abuso) > 5000:
		g.t_abuso = agora
		g.abuso = 0
	g.abuso = int(g.abuso) + 1
	if int(g.abuso) > ABUSO_MAX:
		g.expulso = true
	return false


func _inteiro(x) -> int:
	return int(x) if (x is int or x is float) else 0


func _receber(id: int, dados: PackedByteArray) -> void:
	var g: Dictionary = _gente[id]
	if not _pode(g):
		return
	var m = bytes_to_var(dados)
	if not m is Dictionary:
		return
	g.visto = Time.get_ticks_msec()
	var tipo := str(m.get("t", ""))
	if tipo == "criar" or tipo == "entrar":
		if g.sala == "":
			_entrar(id, tipo, str(m.get("nome", "")), str(m.get("sala", "")), _inteiro(m.get("v", 0)), _inteiro(m.get("u", 0)))
	elif g.sala != "":
		if tipo == "s":
			var d = m.get("d")
			if d is PackedFloat32Array and d.size() >= TAM_ESTADO and d.size() <= TAM_ESTADO_MAX and _estado_valido(d):
				_para_sala(g.sala, {"t": "s", "id": id, "d": d}, id)
		elif tipo == "h" and _salas[g.sala][0] == id and m.get("h") is float and is_finite(m.h) and m.h >= 0.0 and m.h <= 24.0:
			var hm := {"t": "h", "h": m.h}
			if m.get("c") is float and is_finite(m.c):
				hm["c"] = m.c
			if m.get("chuva") is float and is_finite(m.chuva):
				hm["chuva"] = clampf(m.chuva, 0.0, 1.0)
			_para_sala(g.sala, hm, id)
		elif tipo == "nm" and _salas[g.sala][0] == id and m.get("n") is int and m.n >= 0 and m.n <= 60:
			_para_sala(g.sala, {"t": "nm", "n": m.n}, id)
		elif tipo == "mo" and _salas[g.sala][0] == id and m.get("d") is PackedFloat32Array and m.d.size() <= TAM_MO_MAX:
			_para_sala(g.sala, {"t": "mo", "d": m.d}, id)
		elif tipo == "pn" and _salas[g.sala][0] == id and m.get("d") is PackedFloat32Array and m.d.size() <= TAM_PN_MAX:
			_para_sala(g.sala, {"t": "pn", "d": m.d}, id)
		elif tipo == "k":
			var dk = m.get("d")
			if dk is PackedFloat32Array and (dk.size() == 0 or (dk.size() == TAM_PIPA and _estado_valido(dk))):
				_para_sala(g.sala, {"t": "k", "id": id, "d": dk}, id)
		elif tipo == "x" and _salas[g.sala][0] != id and m.get("i") is int and m.i >= 0 and m.i < 32 and m.get("p") is Vector3 and (m.p as Vector3).is_finite():
			_enviar(_salas[g.sala][0], {"t": "x", "i": m.i, "p": m.p})   # convidado cortou um pipeiro: só o dono recebe
		elif tipo == "f" and _salas[g.sala][0] == id and m.get("d") is PackedFloat32Array and m.d.size() >= 3 and m.d.size() <= 180 and _estado_valido(m.d):
			_para_sala(g.sala, {"t": "f", "d": m.d}, id)   # faíscas dos duelos de pipeiro (só o dono manda)
		elif (tipo == "c" or tipo == "a") and m.get("para") is int:
			# corte entre amigos: "c" = ganhei, "a" = perdi e confirmo. Só vai pra quem está na mesma sala.
			var alvo: int = m.para
			if alvo != id and _gente.has(alvo) and _gente[alvo].sala == g.sala:
				if tipo == "a":
					_enviar(alvo, {"t": "a", "de": id})
				elif m.get("p") is Vector3 and (m.p as Vector3).is_finite():
					_enviar(alvo, {"t": "c", "de": id, "p": m.p})
		elif tipo == "e" and m.get("i") is int and m.i >= 0 and m.i < 16:
			_para_sala(g.sala, {"t": "e", "id": id, "i": m.i}, id)   # frase rápida (aparece em cima do boneco)
		elif tipo == "ping":
			_enviar(id, {"t": "pong"})


## Só repassa estado com números de verdade (nada de NaN/infinito) e posição dentro do mundo.
## Sem isso um jogador com defeito quebra o boneco dele na tela de todo mundo.
func _estado_valido(d: PackedFloat32Array) -> bool:
	for v in d:
		if not is_finite(v):
			return false
	for i in 3:
		if absf(d[i]) > 100000.0:
			return false
	return true


func _entrar(id: int, tipo: String, nome: String, codigo: String, versao: int = VERSAO, uid: int = 0) -> void:
	if versao != VERSAO:
		var quem := "Seu app está desatualizado." if versao == 0 else "Versão diferente (sua: %d, a da sala: %d)." % [versao, VERSAO]
		_enviar(id, {"t": "erro", "m": quem + " Todos precisam do mesmo app."})
		return
	codigo = codigo.strip_edges().to_upper()
	if sala_unica:
		codigo = "WIFI"
	elif tipo == "criar":
		codigo = _codigo_novo()
	elif not _salas.has(codigo):
		_enviar(id, {"t": "erro", "m": "A sala %s não existe." % codigo})
		return
	# mesmo jogador voltando (reconexão): derruba a conexão antiga, que pode ainda não ter caído
	if uid != 0:
		var antigos: Array = _salas.get(codigo, []).duplicate()
		for outro in antigos:
			if outro != id and _gente.has(outro) and int(_gente[outro].uid) == uid:
				_remover(outro)
	var membros: Array = _salas.get(codigo, [])
	if membros.size() >= MAX_JOGADORES:
		_enviar(id, {"t": "erro", "m": "Sala cheia (máximo %d)." % MAX_JOGADORES})
		return
	var usados := []
	var lista := []
	for outro in membros:
		usados.append(_gente[outro].slot)
		lista.append([outro, _gente[outro].nome, _gente[outro].slot])
	var slot := 0
	while slot in usados:
		slot += 1
	var apelido := nome.strip_edges().left(14)
	if apelido == "":
		apelido = "Amigo %d" % (slot + 1)
	var g: Dictionary = _gente[id]
	g.sala = codigo
	g.slot = slot
	g.nome = apelido
	g.uid = uid
	_para_sala(codigo, {"t": "entrou", "id": id, "nome": apelido, "slot": slot}, id)
	membros.append(id)
	_salas[codigo] = membros
	_enviar(id, {"t": "ok", "sala": codigo, "slot": slot, "dono": membros[0] == id, "gente": lista})


func _codigo_novo() -> String:
	const LETRAS := "ABCDEFGHJKLMNPQRSTUVWXYZ"
	var c := ""
	while c == "" or _salas.has(c):
		c = ""
		for i in 4:
			c += LETRAS[randi() % LETRAS.length()]
	return c


func _remover(id: int) -> void:
	var g: Dictionary = _gente[id]
	var ws: WebSocketPeer = g.ws
	ws.close()
	_gente.erase(id)
	if g.sala == "" or not _salas.has(g.sala):
		return
	var membros: Array = _salas[g.sala]
	var era_dono: bool = membros[0] == id
	membros.erase(id)
	if membros.is_empty():
		_salas.erase(g.sala)
		return
	_para_sala(g.sala, {"t": "saiu", "id": id}, id)
	if era_dono:
		_enviar(membros[0], {"t": "dono"})


## Codifica a mensagem uma vez só e manda os mesmos bytes pra cada um da sala
## (antes codificava de novo pra cada amigo: com 8 jogadores o celular de quem criou a sala sofria).
func _para_sala(codigo: String, m: Dictionary, menos: int) -> void:
	var bytes := var_to_bytes(m)
	for outro in _salas.get(codigo, []):
		if outro != menos:
			_enviar_bytes(outro, bytes)


func _enviar(id: int, m: Dictionary) -> void:
	_enviar_bytes(id, var_to_bytes(m))


func _enviar_bytes(id: int, bytes: PackedByteArray) -> void:
	if not _gente.has(id):
		return
	var ws: WebSocketPeer = _gente[id].ws
	if ws.get_ready_state() == WebSocketPeer.STATE_OPEN:
		ws.put_packet(bytes)
