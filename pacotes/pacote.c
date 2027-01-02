#define _GNU_SOURCE
// pacote.c - busca, instala, atualiza e remove programas de terminal
// Copyright (c) 2026 dbtechnologia. SPDX-License-Identifier: BSD-2-Clause
//
// Uma lista (o índice) diz o que existe, com o SHA-256 de cada pacote. A primeira vem na imagem; as novas são
// baixadas e só valem com a assinatura ed25519 da chave que também vem na imagem. O pacote baixado só chega ao
// installer do sistema se o SHA-256 for o da lista. Tudo fica em /opt/puredarwin, então remover nunca toca no
// sistema. Nada sobre a placa ou sobre quem usa é enviado: só pedidos GET dos arquivos da lista.

#include <curl/curl.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <openssl/evp.h>
#include <signal.h>
#include <spawn.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

extern char **environ;

// o teste no computador troca a raiz e o installer, o programa da imagem não aceita isso
#ifdef PACOTE_TESTE
static const char *raiz(void) { const char *r = getenv("PACOTE_RAIZ"); return r ? r : ""; }
#define INSTALLER (getenv("PACOTE_INSTALLER"))
#define PROTOCOLOS "https,http,file"
#else
static const char *raiz(void) { return ""; }
#define INSTALLER "/usr/sbin/installer"
#define PROTOCOLOS "https"
#endif

#define ID "org.puredarwin.pacote."
#define PREFIXO "opt/puredarwin"
#define URL_INDICE "https://github.com/dbtechnologia/PureDarwinXmas2026PI/releases/download/pacotes/indice"
#define INDICE_MAX (1024 * 1024)
#define MAX 512

struct pacote {
    char *nome, *versao, *sha, *url, *precisa, *licenca, *descricao;
    uint64_t tamanho, instalado;
    char *aqui;                             // a versão instalada, ou NULL
};

static struct pacote lista[MAX];
static int total;
static uint64_t serie;
static volatile sig_atomic_t parar;

static void aoSinal(int s) { (void)s; parar = 1; }

__attribute__((format(printf, 1, 2), noreturn)) static void erro(const char *fmt, ...)
{
    va_list ap;

    fflush(stdout);
    fputs("pacote: ", stderr);
    va_start(ap, fmt);
    vfprintf(stderr, fmt, ap);
    va_end(ap);
    fputc('\n', stderr);
    exit(1);
}

__attribute__((format(printf, 1, 2))) static char *txt(const char *fmt, ...)
{
    char *s = NULL;
    va_list ap;

    va_start(ap, fmt);
    if (vasprintf(&s, fmt, ap) < 0)
        abort();
    va_end(ap);
    return s;
}

static char *cam(const char *c) { return txt("%s%s", raiz(), c); }

static const char *mb(uint64_t n)
{
    static char b[4][32];
    static int i;
    char *s = b[i = (i + 1) & 3];

    if (n < 1000000)
        snprintf(s, sizeof(b[0]), "%llu KB", (unsigned long long)((n + 999) / 1000));
    else
        snprintf(s, sizeof(b[0]), "%.1f MB", (double)n / 1e6);
    return s;
}

static char *ler(const char *arquivo, size_t max, size_t *len)
{
    int fd = open(arquivo, O_RDONLY);
    char *b;
    size_t n = 0;
    ssize_t r;

    if (fd < 0)
        return NULL;
    b = malloc(max + 1);
    while (b != NULL && n < max && (r = read(fd, b + n, max - n)) > 0)
        n += (size_t)r;
    close(fd);
    if (b != NULL)
        b[n] = 0;
    if (len)
        *len = n;
    return b;
}

// grava ao lado e troca de nome, para uma queda de energia deixar o arquivo velho ou o novo, nunca meio
static int gravar(const char *arquivo, const void *dados, size_t len)
{
    char *novo = txt("%s.novo", arquivo);
    int fd = open(novo, O_WRONLY | O_CREAT | O_TRUNC, 0644), r = -1;

    if (fd >= 0) {
        if (write(fd, dados, len) == (ssize_t)len && fsync(fd) == 0)
            r = 0;
        close(fd);
        if (r == 0)
            r = rename(novo, arquivo);
        if (r != 0)
            unlink(novo);
    }
    free(novo);
    return r;
}

// ---- a lista

static int nomeBom(const char *s)
{
    if (*s == 0 || *s == '.' || *s == '-' || strlen(s) > 64)
        return 0;
    return strspn(s, "abcdefghijklmnopqrstuvwxyz0123456789+-._") == strlen(s);
}

// 1 se o texto é uma lista inteira; guarda o que ela diz quando usar
static int lerIndice(char *t, uint64_t *s, int usar)
{
    char *linha, *resto = t;
    int n = 0;

    linha = strsep(&resto, "\n");
    if (strncmp(linha, "pacotes\t1\t", 10) != 0 || (*s = strtoull(linha + 10, NULL, 10)) == 0)
        return 0;
    while ((linha = strsep(&resto, "\n")) != NULL) {
        char *c[9];
        int i = 0;

        if (strcmp(linha, "fim") == 0) {
            if (usar)
                total = n, serie = *s;
            return 1;
        }
        while (i < 9 && (c[i] = strsep(&linha, "\t")) != NULL && c[i][0] != 0)
            i++;
        if (i != 9 || n == MAX || !nomeBom(c[0]) || strlen(c[4]) != 64)
            return 0;
        if (usar)
            lista[n] = (struct pacote){ .nome = c[0], .versao = c[1], .tamanho = strtoull(c[2], NULL, 10),
                .instalado = strtoull(c[3], NULL, 10), .sha = c[4], .url = c[5], .precisa = c[6],
                .licenca = c[7], .descricao = c[8] };
        n++;
    }
    return 0;
}

static int hex(const char *h, uint8_t *b, size_t n)
{
    for (size_t i = 0; i < n; i++) {
        unsigned v;
        if (sscanf(h + 2 * i, "%2x", &v) != 1)
            return 0;
        b[i] = (uint8_t)v;
    }
    return 1;
}

static int temChave(void)
{
    char *c = cam("/usr/share/pacote/chave.pub");
    int r = access(c, R_OK) == 0;

    free(c);
    return r;
}

static int assinaturaBoa(const char *dados, size_t len, const char *ass, size_t assLen)
{
    char *arq = cam("/usr/share/pacote/chave.pub"), *t = ler(arq, 256, NULL);
    uint8_t chave[32];
    int ok = 0;

    free(arq);
    if (t != NULL && assLen == 64 && hex(t, chave, 32)) {
        EVP_PKEY *k = EVP_PKEY_new_raw_public_key(EVP_PKEY_ED25519, NULL, chave, 32);
        EVP_MD_CTX *m = EVP_MD_CTX_new();
        ok = k != NULL && m != NULL && EVP_DigestVerifyInit(m, NULL, NULL, NULL, k) == 1 &&
            EVP_DigestVerify(m, (const uint8_t *)ass, assLen, (const uint8_t *)dados, len) == 1;
        EVP_MD_CTX_free(m);
        EVP_PKEY_free(k);
    }
    free(t);
    return ok;
}

// a lista da imagem ou a baixada, a mais nova das que valem
static void abrirIndice(void)
{
    char *a = cam("/usr/share/pacote/indice"), *b = cam("/var/db/pacote/indice"), *bs = cam("/var/db/pacote/indice.ass");
    size_t len = 0, alen = 0;
    uint64_t sa = 0, sb = 0;
    char *ta = ler(a, INDICE_MAX, NULL), *tb = ler(b, INDICE_MAX, &len), *as = ler(bs, 4096, &alen);
    char *ca = ta ? strdup(ta) : NULL, *cb = tb ? strdup(tb) : NULL;

    if (tb != NULL && (as == NULL || !assinaturaBoa(tb, len, as, alen) || !lerIndice(cb, &sb, 0)))
        sb = 0;
    if (ta != NULL && !lerIndice(ca, &sa, 0))
        sa = 0;
    if (sa == 0 && sb == 0)
        erro("a lista de programas não está na imagem (%s)", a);
    lerIndice(sb > sa ? tb : ta, &sa, 1);
    free(ca), free(cb), free(as), free(a), free(b), free(bs);
}

// ---- o que está instalado, pelos recibos do installer

static char *recibo(const char *nome, const char *fim)
{
    return txt("%s/var/db/receipts/" ID "%s.%s", raiz(), nome, fim);
}

static char *versaoAqui(const char *nome)
{
    char *arq = recibo(nome, "plist"), *t = ler(arq, 65536, NULL), *v = NULL, *p, *f;

    if (t != NULL && (p = strstr(t, "<key>PackageVersion</key>")) != NULL && (p = strstr(p, "<string>")) != NULL &&
        (f = strstr(p, "</string>")) != NULL)
        v = strndup(p + 8, (size_t)(f - p - 8));
    free(arq), free(t);
    return v;
}

static void verInstalados(void)
{
    for (int i = 0; i < total; i++)
        free(lista[i].aqui), lista[i].aqui = versaoAqui(lista[i].nome);
}

static struct pacote *achar(const char *nome)
{
    for (int i = 0; i < total; i++)
        if (strcasecmp(lista[i].nome, nome) == 0)
            return &lista[i];
    return NULL;
}

static int precisaDe(const struct pacote *p, const char *nome)
{
    size_t l = strlen(nome);

    for (const char *s = p->precisa; s != NULL && *s; s = strchr(s, ',') ? strchr(s, ',') + 1 : NULL)
        if (strncmp(s, nome, l) == 0 && (s[l] == ',' || s[l] == 0))
            return 1;
    return 0;
}

// ---- rede

struct destino { int fd; EVP_MD_CTX *sha; uint64_t n, max; };

static size_t aoReceber(char *b, size_t t, size_t n, void *arg)
{
    struct destino *d = arg;
    size_t len = t * n;

    if (d->n + len > d->max || write(d->fd, b, len) != (ssize_t)len)
        return 0;
    EVP_DigestUpdate(d->sha, b, len);
    d->n += len;
    return len;
}

static const char *mostra;
static uint64_t esperado;

static int aoAndar(void *arg, curl_off_t dt, curl_off_t dn, curl_off_t ut, curl_off_t un)
{
    static time_t antes;
    time_t agora = time(NULL);

    (void)arg, (void)dt, (void)ut, (void)un;
    if (mostra != NULL && esperado > 0 && isatty(1) && agora != antes) {
        antes = agora;
        printf("\r%s: %3d%% de %s ", mostra, (int)((uint64_t)dn * 100 / esperado), mb(esperado));
        fflush(stdout);
    }
    return parar;
}

// 0 e o SHA-256 em soma, ou diz o que houve e devolve -1
static int baixar(const char *url, const char *arquivo, uint64_t max, char soma[65])
{
    char e[CURL_ERROR_SIZE] = "";
    uint8_t md[32];
    struct destino d = { .fd = open(arquivo, O_WRONLY | O_CREAT | O_TRUNC, 0600), .sha = EVP_MD_CTX_new(), .max = max };
    CURL *c = curl_easy_init();
    CURLcode r = CURLE_FAILED_INIT;

    if (d.fd >= 0 && c != NULL && d.sha != NULL) {
        EVP_DigestInit_ex(d.sha, EVP_sha256(), NULL);
        curl_easy_setopt(c, CURLOPT_URL, url);
        curl_easy_setopt(c, CURLOPT_PROTOCOLS_STR, PROTOCOLOS);
        curl_easy_setopt(c, CURLOPT_REDIR_PROTOCOLS_STR, PROTOCOLOS);
        curl_easy_setopt(c, CURLOPT_FOLLOWLOCATION, 1L);
        curl_easy_setopt(c, CURLOPT_MAXREDIRS, 5L);
        curl_easy_setopt(c, CURLOPT_FAILONERROR, 1L);
        curl_easy_setopt(c, CURLOPT_USERAGENT, "pacote/1");
        curl_easy_setopt(c, CURLOPT_CONNECTTIMEOUT, 60L);
        // desiste de uma rede parada, nunca de uma lenta
        curl_easy_setopt(c, CURLOPT_LOW_SPEED_LIMIT, 1L);
        curl_easy_setopt(c, CURLOPT_LOW_SPEED_TIME, 120L);
        curl_easy_setopt(c, CURLOPT_ERRORBUFFER, e);
        curl_easy_setopt(c, CURLOPT_WRITEFUNCTION, aoReceber);
        curl_easy_setopt(c, CURLOPT_WRITEDATA, &d);
        curl_easy_setopt(c, CURLOPT_NOPROGRESS, 0L);
        curl_easy_setopt(c, CURLOPT_XFERINFOFUNCTION, aoAndar);
        r = curl_easy_perform(c);
        if (r == CURLE_OK && fsync(d.fd) != 0)
            r = CURLE_WRITE_ERROR;
    }
    if (d.sha != NULL) {
        EVP_DigestFinal_ex(d.sha, md, NULL);
        for (int i = 0; i < 32; i++)
            snprintf(soma + 2 * i, 3, "%02x", md[i]);
    }
    EVP_MD_CTX_free(d.sha);
    curl_easy_cleanup(c);
    if (d.fd >= 0)
        close(d.fd);
    if (mostra != NULL && isatty(1))
        printf("\r\033[K");
    if (r == CURLE_OK)
        return 0;
    unlink(arquivo);
    fflush(stdout);
    if (parar)
        fprintf(stderr, "pacote: interrompido\n");
    else if (r == CURLE_COULDNT_RESOLVE_HOST || r == CURLE_COULDNT_CONNECT)
        fprintf(stderr, "pacote: sem conexão com a internet (%s)\n", e[0] ? e : curl_easy_strerror(r));
    else if (r == CURLE_PEER_FAILED_VERIFICATION && time(NULL) < 1798502400)
        // a placa não tem relógio com bateria: até a rede acertar a hora, nenhum certificado vale
        fprintf(stderr, "pacote: o relógio do sistema está errado, espere a rede acertá-lo e tente de novo\n");
    else
        fprintf(stderr, "pacote: não consegui baixar %s: %s\n", url, e[0] ? e : curl_easy_strerror(r));
    return -1;
}

// ---- mudanças no sistema

static int rodar(const char *const *argv)
{
    pid_t p;
    int st;

    if (posix_spawn(&p, argv[0], NULL, NULL, (char *const *)argv, environ) != 0)
        return -1;
    while (waitpid(p, &st, 0) < 0)
        if (errno != EINTR)
            return -1;
    return WIFEXITED(st) ? WEXITSTATUS(st) : -1;
}

static int somaArquivo(const char *arq, char soma[65])
{
    static uint8_t b[65536];
    uint8_t md[32];
    ssize_t n;
    int fd = open(arq, O_RDONLY);
    EVP_MD_CTX *m = EVP_MD_CTX_new();

    if (fd < 0)
        return -1;
    EVP_DigestInit_ex(m, EVP_sha256(), NULL);
    while ((n = read(fd, b, sizeof(b))) > 0)
        EVP_DigestUpdate(m, b, (size_t)n);
    close(fd);
    EVP_DigestFinal_ex(m, md, NULL);
    EVP_MD_CTX_free(m);
    for (int i = 0; i < 32; i++)
        snprintf(soma + 2 * i, 3, "%02x", md[i]);
    return n < 0 ? -1 : 0;
}

static int cmpLinha(const void *a, const void *b) { return strcmp(*(char *const *)a, *(char *const *)b); }

static char **linhas(const char *arq, int *n)
{
    size_t len;
    char *t = ler(arq, 16 * 1024 * 1024, &len), *resto = t, *l, **v = NULL;
    int cap = 0;

    *n = 0;
    while (t != NULL && (l = strsep(&resto, "\n")) != NULL) {
        if (*l == 0)
            continue;
        if (*n == cap && (v = realloc(v, sizeof(*v) * (size_t)(cap = cap ? cap * 2 : 256))) == NULL)
            abort();
        v[(*n)++] = l;
    }
    if (*n > 0)
        qsort(v, (size_t)*n, sizeof(*v), cmpLinha);
    return v;
}

// apaga o que está em velhos e não em novos, de dentro para fora; só na pasta própria
static void apagar(char **velhos, int nv, char **novos, int nn)
{
    for (int i = nv - 1; i >= 0; i--) {
        struct stat st;
        char *c;

        if (nn > 0 && bsearch(&velhos[i], novos, (size_t)nn, sizeof(*novos), cmpLinha) != NULL)
            continue;
        if (strncmp(velhos[i], PREFIXO "/", sizeof(PREFIXO)) != 0 || strstr(velhos[i], "..") != NULL)
            continue;
        c = txt("%s/%s", raiz(), velhos[i]);
        if (lstat(c, &st) == 0) {
            if (S_ISDIR(st.st_mode))
                (void)rmdir(c);             // outro pacote pode usar a mesma pasta
            else
                (void)unlink(c);
        }
        free(c);
    }
}

// o que está pela metade se a energia cair: "instalar nome" ou "remover nome"
static void anotar(const char *o, const char *nome)
{
    char *a = cam("/var/db/pacote/andamento"), *t;

    if (o == NULL) {
        sync();
        unlink(a);
    } else {
        t = txt("%s %s\n", o, nome);
        if (gravar(a, t, strlen(t)) != 0)
            erro("não consegui gravar em /var/db/pacote: %s", strerror(errno));
        free(t);
    }
    free(a);
}

static void removerUm(const char *nome)
{
    char *arq = recibo(nome, "files"), *pl = recibo(nome, "plist");
    int n;
    char **v = linhas(arq, &n);

    anotar("remover", nome);
    apagar(v, n, NULL, 0);
    unlink(pl);
    unlink(arq);
    anotar(NULL, NULL);
    free(arq), free(pl);
}

static int instalarUm(struct pacote *p, const char *local)
{
    char *arq = local ? strdup(local) : txt("%s/var/db/pacote/%s.pkg", raiz(), p->nome), *rec = recibo(p->nome, "files");
    char soma[65] = "";
    int r = -1, nv, nn;
    char **velhos, **novos;

    if (local == NULL && (somaArquivo(arq, soma) != 0 || strcmp(soma, p->sha) != 0)) {
        printf("%s %s: baixando %s\n", p->nome, p->versao, mb(p->tamanho));
        fflush(stdout);
        mostra = p->nome, esperado = p->tamanho;
        r = baixar(p->url, arq, p->tamanho, soma);
        mostra = NULL;
        if (r != 0)
            goto fim;
    } else if (local != NULL && somaArquivo(arq, soma) != 0) {
        fprintf(stderr, "pacote: não consegui ler %s\n", local);
        goto fim;
    }
    r = -1;
    if (strcmp(soma, p->sha) != 0) {
        fprintf(stderr, "pacote: %s não confere com a lista, não foi instalado\n", p->nome);
        if (local == NULL)
            unlink(arq);
        goto fim;
    }
    printf("%s %s: instalando\n", p->nome, p->versao);
    fflush(stdout);
    velhos = linhas(rec, &nv);
    anotar("instalar", p->nome);
    {
        char *log = cam("/var/db/pacote/installer.log");
        char *alvo = txt("%s/", raiz());
        const char *cmd[] = { "/bin/sh", "-c", "exec \"$0\" -pkg \"$1\" -target \"$2\" > \"$3\" 2>&1", INSTALLER, arq, alvo, log, NULL };
        r = rodar(cmd);
        if (r != 0) {
            char *t = ler(log, 4096, NULL);
            fprintf(stderr, "pacote: o installer falhou com %s (%d)\n%s", p->nome, r, t ? t : "");
            // sem recibo, o que ele chegou a gravar é refeito ou apagado na próxima vez: a anotação fica
            free(t);
            r = -1;
        }
        free(log), free(alvo);
    }
    if (r == 0) {
        novos = linhas(rec, &nn);
        if (nn > 0)
            apagar(velhos, nv, novos, nn);
        anotar(NULL, NULL);
        if (local == NULL)
            unlink(arq);
        free(p->aqui), p->aqui = strdup(p->versao);
    }
fim:
    free(arq), free(rec);
    return r;
}

static struct pacote *fila[MAX];
static int nfila;

static void enfileirar(struct pacote *p, int refazer)
{
    static int fundo;

    for (int i = 0; i < nfila; i++)
        if (fila[i] == p)
            return;
    if (p->aqui != NULL && strcmp(p->aqui, p->versao) == 0 && !refazer)
        return;
    if (++fundo > 32)
        erro("a lista tem programas que precisam um do outro em círculo");
    if (strcmp(p->precisa, "-") != 0) {
        char *t = strdup(p->precisa), *r = t, *n;
        while ((n = strsep(&r, ",")) != NULL) {
            struct pacote *q = achar(n);
            if (q == NULL)
                erro("%s precisa de %s, que não está na lista", p->nome, n);
            enfileirar(q, 0);
        }
        free(t);
    }
    fundo--;
    fila[nfila++] = p;
}

static int instalarFila(void)
{
    uint64_t baixa = 0, maior = 0, disco = 0;
    char *r = cam("/var/db/pacote");
    struct statvfs v;

    for (int i = 0; i < nfila; i++) {
        baixa += fila[i]->tamanho;
        disco += fila[i]->instalado;
        if (fila[i]->tamanho > maior)
            maior = fila[i]->tamanho;
    }
    // sobra de 64 MB para o sistema continuar trabalhando
    if (statvfs(r, &v) == 0 && (uint64_t)v.f_bavail * v.f_frsize < disco + maior + 64000000)
        erro("falta espaço: são %s, e há %s livres no cartão", mb(disco + maior + 64000000),
            mb((uint64_t)v.f_bavail * v.f_frsize));
    free(r);
    if (nfila > 1) {
        printf("Vou instalar:");
        for (int i = 0; i < nfila; i++)
            printf(" %s", fila[i]->nome);
        printf(" (%s para baixar, %s no cartão)\n", mb(baixa), mb(disco));
    }
    for (int i = 0; i < nfila; i++)
        if (parar || instalarUm(fila[i], NULL) != 0)
            return 1;
    if (nfila > 0) {
        printf("Pronto:");
        for (int i = 0; i < nfila; i++)
            printf(" %s", fila[i]->nome);
        printf("\n");
        if (getenv("PATH") == NULL || strstr(getenv("PATH"), "/" PREFIXO "/bin") == NULL)
            printf("Abra uma nova janela do Terminal para usar.\n");
    }
    return 0;
}

// ---- comandos

static void precisaRoot(char **argv)
{
    char *d;

#ifndef PACOTE_TESTE
    if (geteuid() != 0) {
        char *v[64] = { "sudo", "/usr/bin/pacote" };
        int n = 2;
        for (int i = 1; argv[i] != NULL && n < 63; i++)
            v[n++] = argv[i];
        execv("/usr/bin/sudo", v);
        erro("é preciso ser administrador, e o sudo não abriu: %s", strerror(errno));
    }
    // nada do ambiente de quem chamou muda de onde vem ou para onde vai
    unsetenv("CURL_CA_BUNDLE"), unsetenv("SSL_CERT_FILE"), unsetenv("SSL_CERT_DIR"), unsetenv("OPENSSL_CONF");
#else
    (void)argv;
#endif
    umask(022);
    d = cam("/var/db");
    mkdir(d, 0755);
    free(d);
    d = cam("/var/db/pacote");
    mkdir(d, 0755);
    free(d);
    d = cam("/var/db/pacote/trava");
    int fd = open(d, O_RDWR | O_CREAT | O_CLOEXEC, 0600);
    if (fd < 0)
        erro("não consegui gravar em /var/db/pacote: %s", strerror(errno));
    if (flock(fd, LOCK_EX | LOCK_NB) != 0)
        erro("outro pacote está trabalhando, espere ele terminar");
    free(d);
}

// termina o que uma queda de energia deixou pela metade
static void retomar(void)
{
    char *a = cam("/var/db/pacote/andamento"), *t = ler(a, 256, NULL), *n;
    struct pacote *p;

    if (t != NULL && (n = strchr(t, ' ')) != NULL) {
        *n++ = 0;
        n[strcspn(n, "\n")] = 0;
        if (nomeBom(n)) {
            printf("Terminando o que ficou pela metade: %s %s\n", t, n);
            if (strcmp(t, "remover") == 0)
                removerUm(n);
            else if ((p = achar(n)) != NULL)
                (void)instalarUm(p, NULL);
            verInstalados();
        } else {
            unlink(a);
        }
    }
    free(a), free(t);
}

static int novaLista(void)
{
    char *t = cam("/var/db/pacote/baixado"), *ta = cam("/var/db/pacote/baixado.ass"), soma[65], *d, *as, *copia;
    char *fi = cam("/var/db/pacote/indice"), *fa = cam("/var/db/pacote/indice.ass"), *ua;
    const char *url = URL_INDICE;
    size_t len = 0, alen = 0;
    uint64_t s = 0;
    int r = -1;

#ifdef PACOTE_TESTE
    if (getenv("PACOTE_URL"))
        url = getenv("PACOTE_URL");
#endif
    if (!temChave()) {
        printf("Esta imagem não tem a chave de assinatura, então usa só a lista que veio com ela.\n");
        return 0;
    }
    ua = txt("%s.ass", url);
    if (baixar(url, t, INDICE_MAX, soma) == 0 && baixar(ua, ta, 4096, soma) == 0) {
        d = ler(t, INDICE_MAX, &len), as = ler(ta, 4096, &alen);
        copia = strdup(d);
        if (!assinaturaBoa(d, len, as, alen) || !lerIndice(copia, &s, 0))
            fprintf(stderr, "pacote: a lista baixada não tem a assinatura certa, não vou usá-la\n");
        else if (s < serie)
            fprintf(stderr, "pacote: a lista baixada é mais velha que a daqui, não vou usá-la\n"), r = 0;
        else {
            // a assinatura antes: entre as duas trocas a lista velha deixa de valer e fica a da imagem
            r = gravar(fa, as, alen) == 0 && gravar(fi, d, len) == 0 ? 0 : -1;
            if (r != 0)
                fprintf(stderr, "pacote: não consegui guardar a lista: %s\n", strerror(errno));
        }
        free(copia), free(d), free(as);
    }
    unlink(t), unlink(ta);
    free(t), free(ta), free(fi), free(fa), free(ua);
    return r;
}

static void linha(const struct pacote *p)
{
    const char *e = p->aqui == NULL ? "" : strcmp(p->aqui, p->versao) == 0 ? "  [instalado]" : "  [há versão nova]";

    printf("%-10s %-10s %9s  %s%s\n", p->nome, p->versao, mb(p->tamanho), p->descricao, e);
}

static int buscar(const char *o)
{
    int n = 0;

    for (int i = 0; i < total; i++)
        if (o == NULL || strcasestr(lista[i].nome, o) != NULL || strcasestr(lista[i].descricao, o) != NULL)
            linha(&lista[i]), n++;
    if (n == 0)
        printf("Nenhum programa com \"%s\".\n", o);
    return n == 0;
}

static int listar(void)
{
    int n = 0;

    for (int i = 0; i < total; i++)
        if (lista[i].aqui != NULL)
            printf("%-10s %-10s %s\n", lista[i].nome, lista[i].aqui, lista[i].descricao), n++;
    if (n == 0)
        printf("Nenhum programa instalado. Veja os que existem com: pacote buscar\n");
    return 0;
}

static int info(const char *nome)
{
    struct pacote *p = achar(nome);

    if (p == NULL)
        erro("não conheço %s, veja os que existem com: pacote buscar", nome);
    printf("%s %s\n%s\n\nPara baixar:  %s\nNo cartão:    %s\nPrecisa de:   %s\nLicença:      %s\nInstalado:    %s\n",
        p->nome, p->versao, p->descricao, mb(p->tamanho), mb(p->instalado),
        strcmp(p->precisa, "-") == 0 ? "nada" : p->precisa, p->licenca, p->aqui ? p->aqui : "não");
    return 0;
}

static int instalar(char **nomes)
{
    for (; *nomes != NULL; nomes++) {
        struct pacote *p = NULL;

        if (strchr(*nomes, '/') != NULL || (strlen(*nomes) > 4 && strcmp(*nomes + strlen(*nomes) - 4, ".pkg") == 0)) {
            // um arquivo trazido por pendrive vale se for um dos da lista
            char soma[65];
            if (somaArquivo(*nomes, soma) != 0)
                erro("não consegui ler %s", *nomes);
            for (int i = 0; i < total && p == NULL; i++)
                if (strcmp(lista[i].sha, soma) == 0)
                    p = &lista[i];
            if (p == NULL)
                erro("%s não é um pacote desta lista", *nomes);
            if (instalarUm(p, *nomes) != 0)
                return 1;
            if (strcmp(p->precisa, "-") != 0)
                printf("%s usa também: %s\n", p->nome, p->precisa);
            continue;
        }
        if ((p = achar(*nomes)) == NULL)
            erro("não conheço %s, veja os que existem com: pacote buscar", *nomes);
        if (p->aqui != NULL && strcmp(p->aqui, p->versao) == 0)
            printf("%s %s já está instalado.\n", p->nome, p->aqui);
        enfileirar(p, 0);
    }
    return instalarFila();
}

static int atualizar(char **nomes)
{
    int r = novaLista(), n = 0;

    abrirIndice();
    verInstalados();
    for (int i = 0; i < total; i++) {
        struct pacote *p = &lista[i];
        int quer = *nomes == NULL;
        for (char **s = nomes; *s != NULL; s++)
            quer |= strcasecmp(*s, p->nome) == 0;
        if (quer && p->aqui != NULL && strcmp(p->aqui, p->versao) != 0) {
            printf("%s: %s -> %s\n", p->nome, p->aqui, p->versao);
            enfileirar(p, 0);
            n++;
        }
    }
    if (n == 0) {
        if (r == 0)
            printf("Tudo em dia.\n");
        return r != 0;
    }
    return instalarFila() | (r != 0);
}

static int remover(char **nomes)
{
    char **s;

    for (s = nomes; *s != NULL; s++) {
        char *v = nomeBom(*s) ? versaoAqui(*s) : NULL;
        if (v == NULL)
            erro("%s não está instalado", *s);
        free(v);
        for (int i = 0; i < total; i++) {
            int junto = 0;
            for (char **o = nomes; *o != NULL; o++)
                junto |= strcmp(*o, lista[i].nome) == 0;
            if (!junto && lista[i].aqui != NULL && precisaDe(&lista[i], *s))
                erro("%s precisa de %s, remova os dois juntos: pacote remover %s %s", lista[i].nome, *s, lista[i].nome, *s);
        }
    }
    for (s = nomes; *s != NULL; s++) {
        removerUm(*s);
        printf("%s: removido\n", *s);
    }
    return 0;
}

static int ajuda(void)
{
    printf("pacote - programas de terminal para o Raspberry Pi\n\n"
           "  pacote buscar             mostra todos os programas\n"
           "  pacote buscar editor      procura por uma palavra\n"
           "  pacote info vim           tamanho, licença e versão\n"
           "  pacote instalar git       baixa e instala, com o que ele precisa\n"
           "  pacote atualizar          traz a lista nova e as versões novas\n"
           "  pacote remover git        apaga\n"
           "  pacote listar             os instalados\n\n"
           "Também em inglês: search, info, install, update, remove, list.\n");
    return 0;
}

static int eh(const char *a, const char *b, const char *c, const char *d)
{
    return strcmp(a, b) == 0 || strcmp(a, c) == 0 || (d != NULL && strcmp(a, d) == 0);
}

int main(int argc, char **argv)
{
    const char *c = argc > 1 ? argv[1] : "ajuda";
    struct sigaction sa = { .sa_handler = aoSinal };

    if (eh(c, "ajuda", "help", "--help") || strcmp(c, "-h") == 0)
        return ajuda();
    if (eh(c, "buscar", "search", "procurar") || eh(c, "listar", "list", "ls") || strcmp(c, "info") == 0) {
        abrirIndice();
        verInstalados();
        if (strcmp(c, "info") == 0) {
            if (argc < 3)
                erro("diga o nome, por exemplo: pacote info vim");
            return info(argv[2]);
        }
        return eh(c, "listar", "list", "ls") ? listar() : buscar(argc > 2 ? argv[2] : NULL);
    }
    if (!eh(c, "instalar", "install", NULL) && !eh(c, "atualizar", "update", "upgrade") &&
        !eh(c, "remover", "remove", "uninstall")) {
        fprintf(stderr, "pacote: não conheço o comando %s\n\n", c);
        ajuda();
        return 2;
    }
    if (argc < 3 && !eh(c, "atualizar", "update", "upgrade"))
        erro("diga o nome, por exemplo: pacote %s nano", c);
    precisaRoot(argv);
    sigaction(SIGINT, &sa, NULL);
    sigaction(SIGTERM, &sa, NULL);
    curl_global_init(CURL_GLOBAL_DEFAULT);
    abrirIndice();
    verInstalados();
    retomar();
    if (eh(c, "atualizar", "update", "upgrade"))
        return atualizar(argv + 2);
    return eh(c, "remover", "remove", "uninstall") ? remover(argv + 2) : instalar(argv + 2);
}
