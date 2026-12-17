extends Node
const Sala = preload("res://sala_servidor.gd")
var srv = Sala.new()


func _ready() -> void:
	var porta := Sala.PORTA
	if OS.has_environment("PORT"):
		porta = int(OS.get_environment("PORT"))
	if srv.iniciar(porta) != OK:
		push_error("Não abriu a porta %d" % porta)
		get_tree().quit(1)
		return
	print("Servidor de salas na porta ", porta)


func _process(_delta: float) -> void:
	srv.processar()
