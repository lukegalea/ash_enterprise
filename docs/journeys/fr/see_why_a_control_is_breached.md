---
title: "Voir pourquoi un contrôle est enfreint"
description: "Savoir quel contrôle un client enfreint, ou sur lequel on ne peut pas le juger, et pourquoi."
journey: "see_why_a_control_is_breached"
kind: "how-to"
locale: "fr"
version: 1
declaration: "a81b277c32ba3c14513ab803a29bd306f1ab572b9fb4e00c664231e307711603"
commit: "2e93c724886ad189050c1fe6a1745f7d0270972c"
---

# Voir pourquoi un contrôle est enfreint

Savoir quel contrôle un client enfreint, ou sur lequel on ne peut pas le juger, et pourquoi.

1. Ouvrez **Constatation**. Un ensemble de règles écrites a jugé l'examen d'un client, et chaque ligne est la réponse pour un contrôle.

2. Triez par identifiant du contrôle pour les parcourir un par un. La plupart des contrôles sont respectés et indiquent qu'aucune infraction n'a été observée.

   ![Triez par identifiant du contrôle pour les parcourir un par un. La plupart des contrôles sont respectés et indiquent qu'aucune infraction n'a été observée.](../../../site/src/assets/journeys/dd4bb5359c9cd06fe85eeb05a86c4f3986792985d07dcc7d8b3ed9423a2a853a.png)

3. Le contrôle des sanctions est enfreint. Sa ligne donne la gravité et la raison : le filtrage des sanctions n'est pas validé.

   ![Le contrôle des sanctions est enfreint. Sa ligne donne la gravité et la raison : le filtrage des sanctions n'est pas validé.](../../../site/src/assets/journeys/f945d72b12cf40e294de35b72f105203554fcb06b0dd67a0d7ab6127bfdbf04f.png)

4. Personne n'a indiqué si l'identité de ce client a été confirmée. Les règles ne comptent pas cela comme une réussite : le contrôle apparaît comme inconnu et nomme le fait manquant.

   ![Personne n'a indiqué si l'identité de ce client a été confirmée. Les règles ne comptent pas cela comme une réussite : le contrôle apparaît comme inconnu et nomme le fait manquant.](../../../site/src/assets/journeys/07040711b2fbbdc51b1908ef7680b65b1ad0e5f029753fd9878b4cc4d23ee6e3.png)

Le manquement et l'élément manquant sont chacun nommés, avec le contrôle dont ils relèvent.
