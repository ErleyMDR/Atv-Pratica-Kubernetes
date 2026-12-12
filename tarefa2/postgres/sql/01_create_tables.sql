-- Mock de uma tabela de cadeiras (Implementação melhor seria -> disciplina 1 : N cadeira )

CREATE TABLE IF NOT EXISTS cadeira (
    id  uuid NOT NULL PRIMARY KEY,
    nome varchar(255) NOT NULL,
    sigla varchar(10),
    semestre varchar(15) NOT NULL,
    ativa bool NOT NULL DEFAULT TRUE
);

CREATE TABLE IF NOT EXISTS trabalho (
    id  uuid NOT NULL PRIMARY KEY,
    nome  varchar(255) NOT NULL,
    tipo varchar(100) NULL,
    descricao text NULL,
    cadeira_id  uuid NOT NULL,
    FOREIGN KEY (cadeira_id) REFERENCES cadeira(id)
);

CREATE TABLE IF NOT EXISTS tarefa (
    id  uuid NOT NULL PRIMARY KEY,
    numero  int NOT NULL,
    descricao  text NULl,
    trabalho_id  uuid NOT NULL,
    concluida  bool NOT NULL DEFAULT false,
    concluida_em  TIMESTAMPTZ NULL,
    criada_em TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    atualizada_em TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY (trabalho_id) REFERENCES trabalho(id)
);

