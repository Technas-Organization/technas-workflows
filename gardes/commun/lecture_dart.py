#!/usr/bin/env python3
"""Lire du Dart depuis une garde, sans se raconter d'histoires.

Deux outils, partagés parce que deux gardes les utilisaient déjà et qu'une
troisième allait les recopier :

* [blanchir] retire les commentaires — une garde qui se satisfait de sa propre
  prose ne garde rien ;
* [masquer] retire AUSSI le contenu des chaînes — pour apparier des
  parenthèses (`Text('(')`, `'https://…'` ne doivent ni ouvrir un appel ni
  commencer un commentaire) ;
* [corps_de_methode] borne la lecture à UNE méthode — chercher dans le fichier
  entier laisse une garde verte parce qu'une AUTRE méthode porte le mot
  attendu, la façon la plus banale de garder zéro tout en affichant vert.
"""
from __future__ import annotations

import re


def blanchir(source: str) -> str:
    """Retire commentaires de ligne et de bloc, en gardant les longueurs."""
    sortie = []
    i, n = 0, len(source)
    while i < n:
        if source.startswith("//", i):
            fin = source.find("\n", i)
            fin = n if fin == -1 else fin
            sortie.append(" " * (fin - i))
            i = fin
        elif source.startswith("/*", i):
            fin = source.find("*/", i + 2)
            fin = n if fin == -1 else fin + 2
            sortie.append(re.sub(r"[^\n]", " ", source[i:fin]))
            i = fin
        else:
            sortie.append(source[i])
            i += 1
    return "".join(sortie)


def masquer(source: str) -> str:
    """Retire commentaires ET contenus de chaînes, en gardant les longueurs.

    Pour apparier des parenthèses : `Text('(')` ou `'https://…'` ne doivent
    ni ouvrir un appel ni commencer un commentaire. Les guillemets et les
    retours à la ligne restent ; tout le reste d'une chaîne (interpolations
    comprises) devient des espaces.
    """
    n = len(source)
    sortie = list(source)

    def blanc(a: int, b: int) -> None:
        for k in range(a, b):
            if sortie[k] != "\n":
                sortie[k] = " "

    def chaine(i: int) -> int:
        """[i] est sur l'ouverture d'une chaîne ; rend l'index après elle."""
        brut = False
        if source[i] in "rR":
            brut = True
            i += 1
        q = source[i]
        triple = source.startswith(q * 3, i)
        fin_q = q * 3 if triple else q
        debut = i
        i += len(fin_q)
        while i < n:
            c = source[i]
            if not brut and c == "\\":
                i += 2
                continue
            if source.startswith(fin_q, i):
                blanc(debut + len(fin_q), i)
                return i + len(fin_q)
            if not triple and c == "\n":
                blanc(debut + 1, i)
                return i
            if not brut and source.startswith("${", i):
                i = code(i + 2, fermeture="}")
                continue
            i += 1
        blanc(debut + len(fin_q), n)
        return n

    def code(i: int, fermeture: str | None = None) -> int:
        profondeur = 0
        while i < n:
            if source.startswith("//", i):
                fin = source.find("\n", i)
                fin = n if fin == -1 else fin
                blanc(i, fin)
                i = fin
                continue
            if source.startswith("/*", i):
                fin = source.find("*/", i + 2)
                fin = n if fin == -1 else fin + 2
                blanc(i, fin)
                i = fin
                continue
            c = source[i]
            if c in "'\"" or (
                c in "rR"
                and i + 1 < n
                and source[i + 1] in "'\""
                and (i == 0 or not (source[i - 1].isalnum() or source[i - 1] == "_"))
            ):
                i = chaine(i)
                continue
            if fermeture is not None:
                if c == "{":
                    profondeur += 1
                elif c == "}":
                    if profondeur == 0:
                        return i + 1
                    profondeur -= 1
            i += 1
        return n

    code(0)
    return "".join(sortie)


def corps_de_methode(source: str, signature: str) -> str | None:
    """Le corps de la méthode ouverte par [signature], accolades appariées.

    Chercher dans le fichier entier laisserait une garde verte parce qu'une
    AUTRE méthode porte le mot attendu — la façon la plus banale de garder
    zéro tout en affichant vert.

    ⚠️ Deux pièges, tombés dedans l'un après l'autre :

    * une liste de paramètres NOMMÉS porte une accolade (`{int limite = 100}`),
      donc le premier `{` venu n'est pas le corps — on appaire d'abord les
      parenthèses de la signature ;
    * la signature peut être donnée ouverte (`chargerLeFil(`) ou fermée
      (`Widget build(BuildContext context)`). Partir du dernier caractère de
      la signature marchait pour la première et jamais pour la seconde : on
      part de la première parenthèse OUVRANTE, quelle que soit la forme.
    """
    debut = source.find(signature)
    if debut == -1:
        return None
    i = source.find("(", debut)
    if i == -1:
        return None
    profondeur = 0
    while i < len(source):
        if source[i] == "(":
            profondeur += 1
        elif source[i] == ")":
            profondeur -= 1
            if profondeur == 0:
                break
        i += 1
    if profondeur != 0:
        return None
    ouvrante = source.find("{", i)
    if ouvrante == -1:
        return None
    profondeur = 0
    for j in range(ouvrante, len(source)):
        if source[j] == "{":
            profondeur += 1
        elif source[j] == "}":
            profondeur -= 1
            if profondeur == 0:
                return source[ouvrante : j + 1]
    return None


def corps_de_methode_contenant(
    source: str, signature: str, marqueur: str
) -> str | None:
    """Le corps de LA méthode [signature] qui contient [marqueur].

    🔴 Un fichier d'écran porte plusieurs `Widget build(BuildContext)` — celui
    de l'état, celui du widget d'attente, celui d'une tuile privée. Prendre le
    premier venu fait rougir une garde sur du code correct, ou pire la fait
    verdir en lisant le mauvais corps.
    """
    depart = 0
    while True:
        i = source.find(signature, depart)
        if i == -1:
            return None
        corps = corps_de_methode(source[i:], signature)
        if corps is not None and marqueur in corps:
            return corps
        depart = i + len(signature)


def appels(source: str, nom: str) -> list[str]:
    """Les listes d'arguments de chaque appel à [nom], parenthèses appariées.

    🔴 16/09/2026 — une garde qui COMPTE les `contexteReservation:` du fichier
    et les compare au nombre d'ouvertures ne relie aucun argument à SON appel :
    un `contexteReservation:` posé ailleurs compense la perte d'un vrai, et
    `contexteReservation: null` satisfait le comptage aussi bien qu'une vraie
    réservation. On lit donc chaque appel, séparément.
    """
    sortie: list[str] = []
    depart = 0
    while True:
        i = source.find(nom, depart)
        if i == -1:
            return sortie
        j = i + len(nom)
        while j < len(source) and source[j].isspace():
            j += 1
        if j >= len(source) or source[j] != "(":
            depart = i + len(nom)
            continue
        profondeur = 0
        k = j
        while k < len(source):
            if source[k] == "(":
                profondeur += 1
            elif source[k] == ")":
                profondeur -= 1
                if profondeur == 0:
                    break
            k += 1
        if profondeur != 0:
            return sortie
        sortie.append(source[j + 1 : k])
        depart = k + 1


def _blocs_de_if(source: str) -> list[tuple[str, int, int]]:
    """Chaque `if (…) …` du source, en (condition, début du corps, fin).

    Les bornes sont des INDEX, pas le texte : deux corps identiques dans un
    même fichier — le cas courant d'un `{ return; }` — rendraient toute
    recherche par sous-chaîne ambiguë, et la garde lirait le mauvais bloc.
    """
    sortie: list[tuple[str, int, int]] = []
    for m in re.finditer(r"\bif\s*\(", source):
        i = m.end() - 1
        profondeur = 0
        j = i
        while j < len(source):
            if source[j] == "(":
                profondeur += 1
            elif source[j] == ")":
                profondeur -= 1
                if profondeur == 0:
                    break
            j += 1
        if profondeur != 0:
            continue
        condition = source[i + 1 : j]
        k = j + 1
        while k < len(source) and source[k].isspace():
            k += 1
        if k >= len(source):
            continue
        if source[k] != "{":
            fin = source.find(";", k)
            sortie.append((condition, k, (fin + 1) if fin != -1 else len(source)))
            continue
        profondeur = 0
        for l in range(k, len(source)):
            if source[l] == "{":
                profondeur += 1
            elif source[l] == "}":
                profondeur -= 1
                if profondeur == 0:
                    sortie.append((condition, k, l + 1))
                    break
    return sortie


def bloc_if_contenant(source: str, marqueur: str) -> tuple[str, str] | None:
    """Le `if` le plus INTERNE dont le corps contient [marqueur].

    🔴 16/09/2026 — la garde d'attente du fil cherchait `!_filRendu` n'importe
    où dans le `build`. Or ce `build` porte DEUX portes indépendantes (la
    notification, la réservation) : supprimer entièrement celle de la
    réservation laissait la sous-chaîne vivante grâce à l'autre, et la garde
    verte. On juge chaque porte par SON bloc.
    """
    candidats = [
        (cond, source[a:b])
        for cond, a, b in _blocs_de_if(source)
        if marqueur in source[a:b]
    ]
    if not candidats:
        return None
    return min(candidats, key=lambda c: len(c[1]))


def conditions_des_retours(source: str) -> list[str | None]:
    """Pour chaque `return` de [source], la condition du `if` qui le porte.

    `None` quand le `return` n'est sous aucun `if` — un retour inconditionnel.

    🔴 16/09/2026 — chercher UNE orthographe du défaut (`if (racine != null`)
    n'en garde aucune autre : `if (racine == null) return;`, la forme la plus
    naturelle, passait. On énumère les sorties et on n'autorise que celles
    qu'on a décidé d'autoriser.
    """
    blocs = _blocs_de_if(source)
    sortie: list[str | None] = []
    for m in re.finditer(r"\breturn\b", source):
        portant = [cond for cond, a, b in blocs if a <= m.start() < b]
        sortie.append(min(portant, key=len) if portant else None)
    return sortie


def valeur_nommee(arguments: str, nom: str) -> str | None:
    """La valeur de l'argument nommé [nom] dans une liste d'[arguments].

    🔴 16/09/2026 — une garde qui cherchait `contexteReservation\\s*:` était
    satisfaite par `contexteReservation: null` : elle constatait le NOM sans
    jamais regarder la valeur. On borne la valeur à la virgule de MÊME niveau,
    parce qu'une valeur en porte elle-même (`Builder(a, b)`).
    """
    m = re.search(rf"\b{re.escape(nom)}\s*:", arguments)
    if m is None:
        return None
    i = m.end()
    profondeur = 0
    for j in range(i, len(arguments)):
        c = arguments[j]
        if c in "([{":
            profondeur += 1
        elif c in ")]}":
            profondeur -= 1
        elif c == "," and profondeur == 0:
            return arguments[i:j].strip()
    return arguments[i:].strip()


def corps_de_classe(source: str, nom: str) -> str | None:
    """Le corps de la classe [nom], accolades appariées.

    🔴 [corps_de_methode] ne sait PAS lire une classe : il apparie d'abord les
    PARENTHÈSES de la signature, et une déclaration de classe n'en a pas
    (`class _RailDefilant extends StatelessWidget {`). Il rendait donc `None`,
    et une garde qui suit une indirection vers un widget nommé concluait que
    la règle avait disparu — alors qu'elle venait seulement d'être factorisée.
    """
    for m in re.finditer(rf"\bclass\s+{re.escape(nom)}\b", source):
        ouvrante = source.find("{", m.end())
        if ouvrante == -1:
            continue
        profondeur = 0
        for j in range(ouvrante, len(source)):
            if source[j] == "{":
                profondeur += 1
            elif source[j] == "}":
                profondeur -= 1
                if profondeur == 0:
                    return source[ouvrante : j + 1]
    return None
