# Shared iOS Fastlane helper for ALL Technas Flutter apps.
#
# Single source of truth — hosted in Technas-Organization/technas-workflows and
# checked out next to the caller app by the reusable deploy-flutter-ios.yml
# workflow, which exports its directory as TECHNAS_FASTLANE_HELPERS.
#
# Per-app Fastfile loads it like this (no vendored copy needed):
#
#   helper = ENV['TECHNAS_FASTLANE_HELPERS']
#   require File.join(helper, 'TechnasIosHelper')
#   # ... then inside a lane:
#   extend TechnasIosHelper
#   technas_release_ios(app_identifier: 'fr.technas.xxx', app_name: 'MyApp')
#
# Assumes the app keeps `get_flutter_version.sh` at the Flutter app root (one dir
# above ios/) — used by technas_update_version to stamp the build number.

require 'base64'
require 'json'
require 'net/http'
require 'openssl'
require 'uri'

module TechnasIosHelper
  def technas_update_version(extra_plists: [])
    version = sh("cd ../.. && sh get_flutter_version.sh").strip.split('+')
    # Build number = minutes since 2020-01-01 UTC. Strictly monotonic across
    # every CI run, so no human ever has to bump the pubspec `+build` again —
    # fixes TestFlight "bundle version must be higher than the previously
    # uploaded version". Kept < Android's 2.1e9 versionCode cap on purpose so
    # the Android reusable reuses the exact same scheme (--build-number).
    build_number = ((Time.now.to_i - 1_577_836_800) / 60).to_s
    # App extensions (extra_plists) MUST carry the same CFBundleShortVersionString
    # and CFBundleVersion as the containing app or App Store validation rejects
    # the build (e.g. the ImageNotification notification-service extension).
    (["Runner/Info.plist"] + extra_plists).each do |plist_path|
      sh "cd .. && plutil -replace CFBundleShortVersionString -string '#{version[0]}' #{plist_path}"
      sh "cd .. && plutil -replace CFBundleVersion -string '#{build_number}' #{plist_path}"
      sh(%(cd .. && /usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" #{plist_path}))
      sh(%(cd .. && /usr/libexec/PlistBuddy -c "Print CFBundleVersion" #{plist_path}))
    end
  end

  # Clé App Store Connect — construite à l'IDENTIQUE par toutes les lanes qui
  # parlent à Apple (release, build_only, development). Extraite ici à la 2e
  # utilisation : dupliquer les 5 ENV c'est se garantir qu'un jour l'une des
  # copies aura un nom de variable en retard sur l'autre.
  # Soumet à la vérification App Store la version déjà montée, avec les notes
  # de version VERSIONNÉES dans le dépôt du produit.
  #
  # 🔴 §23.493. Fondateur, 09/09/2026 : « comment faire pour que ça ne s'auto
  # deco pas ça ». La durée de session App Store Connect n'est pas réglable —
  # la vraie réponse est de ne plus passer par le navigateur.
  #
  # Ce qui a coûté une soirée le 08/09 : deux apps à soumettre à la main, les
  # notes de version recopiées en QUATRE langues dans un formulaire, une
  # session expirée au milieu, et aucune trace de ce qui a été écrit. Les notes
  # vivent désormais dans `<app>/ios/fastlane/metadata/<locale>/release_notes.txt`
  # — elles passent en revue de code comme le reste, et se relisent dans
  # l'historique.
  #
  # Le binaire n'est PAS renvoyé (`skip_binary_upload`) : il vient d'être monté
  # par `upload_to_testflight` dans la même lane. Les captures non plus : elles
  # ne changent pas à chaque correctif, et les réenvoyer allongerait la
  # soumission sans rien apporter.
  #
  # ⚠️ `submission_information` DÉCLARE des choses à Apple. Ces valeurs ne sont
  # pas choisies ici, elles CONSTATENT ce que le binaire dit déjà :
  #
  #   * `export_compliance_uses_encryption: false` reprend
  #     `ITSAppUsesNonExemptEncryption = false` de l'Info.plist des deux apps.
  #
  #   * 🔴 L'IDFA. Corrigé le 10/09/2026, run de soumission ARRÊTÉ en vol pour
  #     ça. On déclarait `add_id_info_uses_idfa: false`, en se justifiant du seul
  #     SDK Facebook (`FacebookAdvertiserIDCollectionEnabled = FALSE`) — en
  #     oubliant AdMob, qui est lié dans les DEUX apps
  #     (`GADApplicationIdentifier` dans `ios/Runner/Info.plist:87`, via
  #     `packages/technas_ads` → `google_mobile_ads`) et à qui `deploy-ios.yml`
  #     pousse ses `BG_ADMOB_*_UNIT_IOS`. La documentation du produit disait déjà
  #     l'inverse de la lane : `docs/store-listing/README.md` — « IDFA :
  #     répondre OUI (diffuser des annonces dans l'app) ».
  #
  #     La forme exacte compte autant que le OUI. Une app qui SERT des annonces
  #     sans invite ATT déclare `serves_ads`, et RIEN d'autre :
  #     `NSUserTrackingUsageDescription` n'existe dans aucun des deux
  #     `Info.plist`, donc l'invite de suivi n'existe pas — et déclarer du suivi
  #     inter-apps sans invite est un REJET automatique. D'où
  #     `tracks_install: false`, `tracks_action: false`, et
  #     `limits_tracking: true` (l'app respecte « Limiter le suivi publicitaire »).
  #
  # Déclarer faux à Apple n'est pas un détail de CI : si l'un de ces faits change
  # dans l'app, il DOIT changer ici. La garde
  # `check_la_soumission_ne_declare_rien_de_faux.py` côté produit lit désormais
  # AdMob autant que Facebook — elle ne regardait que Facebook, et restait donc
  # verte sur la contradiction pendant que la lane mentait.
  #
  # [publier_automatiquement] à `false` : la version approuvée attend une
  # publication explicite. Passer à `true` met en vente dès l'approbation, ce
  # qui n'est pas une décision d'outil.
  # [version] : la version MARKETING à soumettre. Par défaut, celle du pubspec.
  #
  # 🔴 10/09/2026 — indispensable pour soumettre SANS reconstruire. Les deux
  # `Info.plist` portent `$(FLUTTER_BUILD_NAME)`, une variable qui ne se résout
  # qu'au build : `deliver` ne peut pas en déduire la version. Dans la lane
  # `release_et_soumission` ça ne se voyait pas — `technas_update_version` avait
  # déjà écrit la valeur littérale juste avant. Une lane qui ne construit pas
  # doit donc la DIRE, sinon `deliver` cherche une version nommée
  # « $(FLUTTER_BUILD_NAME) » et ne la trouve jamais.
  def technas_soumettre_pour_verification(
    app_identifier:,
    publier_automatiquement: false,
    version: nil,
    dossier_metadata: "metadata"
  )
    api_key = technas_cle_app_store_connect
    metadata = File.join(Dir.pwd, dossier_metadata)
    version ||= sh("cd ../.. && sh get_flutter_version.sh").strip.split('+').first

    unless Dir.exist?(metadata)
      FastlaneCore::UI.user_error!(
        "Notes de version introuvables : #{metadata}. " \
        "Attendu <app>/ios/fastlane/metadata/<locale>/release_notes.txt. " \
        "Soumettre sans notes, c'est publier une mise à jour muette."
      )
    end

    locales = Dir.children(metadata).select { |d| File.directory?(File.join(metadata, d)) }
    vides = locales.reject do |loc|
      f = File.join(metadata, loc, "release_notes.txt")
      File.exist?(f) && !File.read(f).strip.empty?
    end
    unless vides.empty?
      FastlaneCore::UI.user_error!(
        "Notes de version manquantes ou vides pour : #{vides.join(', ')}. " \
        "App Store REFUSE une soumission dont une langue n'a pas ses notes."
      )
    end

    FastlaneCore::UI.message("Soumission avec les notes de #{locales.sort.join(', ')}")

    FastlaneCore::UI.message("Soumission de la version #{version}")

    refusee = begin
      technas_soumission_refusee(app_identifier)
    rescue StandardError => e
      # Lecture impossible : la soumission se passe comme avant cette reprise.
      FastlaneCore::UI.important("Soumission refusée : lecture impossible (#{e.message}).")
      nil
    end
    if refusee
      FastlaneCore::UI.important(
        "Soumission refusée encore ouverte (#{refusee['id']}) : elle sera renvoyée avec le nouveau build."
      )
    end

    begin
      deliver(
        api_key: api_key,
        app_identifier: app_identifier,
        app_version: version,
        metadata_path: metadata,
        skip_binary_upload: true,
        skip_screenshots: true,
        overwrite_screenshots: false,
        force: true,
        submit_for_review: true,
        automatic_release: publier_automatiquement,
        precheck_include_in_app_purchases: false,
        submission_information: {
          export_compliance_uses_encryption: false,
          add_id_info_uses_idfa: true,
          add_id_info_serves_ads: true,
          add_id_info_tracks_install: false,
          add_id_info_tracks_action: false,
          add_id_info_limits_tracking: true
        }
      )
    rescue StandardError => e
      raise unless refusee && e.message.include?(SOUMISSION_DEJA_OUVERTE)

      technas_renvoyer_la_soumission_refusee!(refusee, version: version)
    end
  end

  # 🔴 04/11/2026 — après un refus, la soumission refusée reste OUVERTE chez
  # Apple (`UNRESOLVED_ISSUES`), et `deliver` ne sait qu'en créer une neuve :
  # « Cannot submit for review - A review submission is already in progress »
  # (Auria 1.7.117, run 41813765287). Il lève ce refus en DERNIER
  # (`Deliver::SubmitForReview#create_review_submission`) : le build est déjà
  # posé sur la version, l'export et les déclarations publicitaires aussi. On
  # renvoie alors LA soumission refusée, comme « Renvoyer » dans App Store
  # Connect : ses éléments refusés marqués résolus, puis `submitted: true`.
  # Elle garde ses autres éléments (achats, groupes d'abonnements) et le fil de
  # réponse à Apple.
  SOUMISSION_DEJA_OUVERTE = "A review submission is already in progress".freeze

  # Un appel à l'API App Store Connect, avec la clé de la lane. Rend le JSON ;
  # une réponse en erreur arrête la lane.
  def technas_asc(methode, chemin, corps = nil)
    require "spaceship"
    @technas_jeton_asc ||= Spaceship::ConnectAPI::Token.create(
      key_id: ENV["APP_STORE_API_KEY_ID"],
      issuer_id: ENV["APP_STORE_ISSUER_ID"],
      filepath: ENV["APP_STORE_KEY_FILEPATH"]
    )
    uri = URI("https://api.appstoreconnect.apple.com#{chemin}")
    requete = { get: Net::HTTP::Get, patch: Net::HTTP::Patch }.fetch(methode).new(uri)
    requete["Authorization"] = "Bearer #{@technas_jeton_asc.text}"
    if corps
      requete["Content-Type"] = "application/json"
      requete.body = JSON.generate(corps)
    end
    reponse = Net::HTTP.start(uri.host, uri.port, use_ssl: true) { |http| http.request(requete) }
    unless reponse.is_a?(Net::HTTPSuccess)
      FastlaneCore::UI.user_error!(
        "App Store Connect #{methode.to_s.upcase} #{uri.path} : #{reponse.code} #{reponse.body.to_s[0, 300]}"
      )
    end
    JSON.parse(reponse.body)
  end

  # La soumission iOS refusée et encore ouverte de l'app, ou nil.
  def technas_soumission_refusee(app_identifier)
    app = technas_asc(:get, "/v1/apps?" + URI.encode_www_form("filter[bundleId]" => app_identifier))["data"]
          .find { |a| a.dig("attributes", "bundleId") == app_identifier }
    return nil unless app

    technas_asc(:get, "/v1/reviewSubmissions?" + URI.encode_www_form(
      "filter[app]" => app["id"], "filter[platform]" => "IOS", "filter[state]" => "UNRESOLVED_ISSUES"
    ))["data"].first
  end

  def technas_renvoyer_la_soumission_refusee!(soumission, version:)
    id = soumission["id"]
    elements = technas_asc(:get, "/v1/reviewSubmissions/#{id}/items?" +
                                 URI.encode_www_form("limit" => 200, "include" => "appStoreVersion"))
    versions = (elements["included"] || []).select { |i| i["type"] == "appStoreVersions" }
    la_version = versions.find { |v| v.dig("attributes", "versionString") == version }
    unless la_version
      FastlaneCore::UI.user_error!(
        "La soumission refusée #{id} ne porte pas la version #{version} " \
        "(#{versions.map { |v| v.dig('attributes', 'versionString') }.join(', ')}) : on ne la renvoie pas à l'aveugle."
      )
    end
    build = technas_asc(:get, "/v1/appStoreVersions/#{la_version['id']}/build").dig("data", "attributes", "version")

    refuses = elements["data"].select { |e| e.dig("attributes", "state") == "REJECTED" }
    refuses.each do |e|
      technas_asc(:patch, "/v1/reviewSubmissionItems/#{e['id']}",
                  { data: { type: "reviewSubmissionItems", id: e["id"], attributes: { resolved: true } } })
    end
    etat = technas_asc(:patch, "/v1/reviewSubmissions/#{id}",
                       { data: { type: "reviewSubmissions", id: id, attributes: { submitted: true } } })
    FastlaneCore::UI.message(
      "Soumission #{id} renvoyée : #{version} (build #{build}), #{refuses.size} élément(s) refusé(s) " \
      "marqué(s) résolu(s), état #{etat.dig('data', 'attributes', 'state')}."
    )
  end

  # Où en est la vérification App Store, sans ouvrir de navigateur.
  #
  # 🔴 §23.494. Fondateur, 09/09/2026 : « ajoute la lecture du statut à la CI ».
  # Le statut d'une soumission ne se lit aujourd'hui que dans App Store Connect,
  # dont la session expire — c'est ce qui a coûté la soirée du 08/09. L'API,
  # elle, répond avec la clé qu'on a déjà.
  #
  # Rend un tableau de hashes { version, etat, build } — l'appelant décide quoi
  # en faire. La lane, elle, se contente d'AFFICHER : décider qu'un état est
  # une anomalie est un choix de politique, pas de lecture.
  def technas_statut_app_store(app_identifier:)
    require "spaceship"

    Spaceship::ConnectAPI.token = Spaceship::ConnectAPI::Token.create(
      key_id: ENV["APP_STORE_API_KEY_ID"],
      issuer_id: ENV["APP_STORE_ISSUER_ID"],
      filepath: ENV["APP_STORE_KEY_FILEPATH"]
    )

    app = Spaceship::ConnectAPI::App.find(app_identifier)
    if app.nil?
      FastlaneCore::UI.user_error!("App introuvable sur App Store Connect : #{app_identifier}")
    end

    app.get_app_store_versions.map do |v|
      build = begin
        v.build&.version
      rescue StandardError
        nil
      end
      { version: v.version_string, etat: v.app_store_state, build: build }
    end
  end

  def technas_cle_app_store_connect
    app_store_connect_api_key(
      key_id: ENV["APP_STORE_API_KEY_ID"],
      issuer_id: ENV["APP_STORE_ISSUER_ID"],
      key_filepath: ENV["APP_STORE_KEY_FILEPATH"],
      duration: 1200,
      in_house: false
    )
  end

  # Appareils de test d'un produit, lus depuis <app>/ios/fastlane/appareils_de_test.json
  # ({"iPhone de X": "<UDID>"}). Le fichier est VERSIONNÉ : ajouter un iPhone
  # est un commit, pas une manipulation manuelle dans le portail Apple qu'aucune
  # trace ne rattrape. Absent ou vide => aucun enregistrement, pas une erreur
  # (les produits mono-machine n'en ont pas besoin).
  def technas_appareils_de_test
    # Une lane s'exécute avec Dir.pwd = <app>/ios/fastlane (c'est pourquoi le
    # reste du helper fait `cd ..`). Le fichier est donc à côté du Fastfile.
    chemin = File.join(Dir.pwd, 'appareils_de_test.json')
    return {} unless File.exist?(chemin)

    appareils = JSON.parse(File.read(chemin))
    appareils.each do |nom, udid|
      # Un UDID mal formé est refusé par Apple avec un message qui ne désigne
      # PAS le fichier fautif. On échoue ici, en nommant l'entrée.
      next if udid =~ /\A[0-9A-Fa-f]{40}\z/ || udid =~ /\A[0-9]{8}-[0-9A-Fa-f]{16}\z/

      FastlaneCore::UI.user_error!("appareils_de_test.json : UDID invalide pour « #{nom} » (#{udid}). " \
                                   "Attendu 40 hexa (avant iPhone XS) ou 8 chiffres + '-' + 16 hexa.")
    end
    appareils
  end

  # Profils de DÉVELOPPEMENT — le chemin `flutter run` sur un iPhone PHYSIQUE.
  #
  # 🔴 Pourquoi une lane séparée et pas une option de `release` : les deux ne
  # signent pas la même chose. `release` produit un profil `appstore`, qui ne
  # contient AUCUN appareil et ne peut donc pas lancer l'app sur un iPhone
  # branché — c'est exactement ce qui manquait le 07/09/2026 (identité de
  # développement présente, 0 profil installé). Un profil `development` porte
  # la liste des appareils enregistrés ; il faut donc enregistrer AVANT de
  # (re)générer, et `force_for_new_devices` sans `register_devices` régénère un
  # profil identique, sans le nouvel iPhone.
  #
  # Aucun build ici : la lane fabrique et publie des profils dans le dépôt
  # Match, puis les installe sur la machine qui l'exécute. Elle est faite pour
  # tourner sur le Mac auquel l'iPhone est appairé.
  def technas_development_profiles(app_identifier:, extensions: [], readonly: false,
                                   cabler_le_projet: false)
    setup_ci(force: true) unless ENV["TECHNAS_MATCH_LOCAL"].to_s.downcase == "true"

    api_key = technas_cle_app_store_connect
    appareils = technas_appareils_de_test

    # readonly: aucune écriture chez Apple ni dans le dépôt Match — on ne fait
    # qu'installer les profils existants. C'est le mode d'un poste qui veut
    # juste lancer l'app ; l'enregistrement d'appareil n'y a pas sa place.
    register_devices(devices: appareils, api_key: api_key) if !readonly && !appareils.empty?

    match(
      type: "development",
      readonly: readonly,
      force_for_new_devices: !readonly,
      api_key: api_key,
      git_url: ENV["MATCH_GIT_URL"],
      app_identifier: ([app_identifier] + extensions.map { |e| e[:identifier] }).flatten
    )

    technas_cabler_signature_debug(app_identifier: app_identifier, extensions: extensions) if cabler_le_projet
  end

  # Écrit la signature MANUELLE de la configuration Debug sur les profils Match.
  #
  # 🔴 07/09/2026 — SANS ÇA, INSTALLER LES PROFILS NE SUFFIT PAS, ET LE MESSAGE
  # D'ERREUR DÉSIGNE LA MAUVAISE CAUSE.
  #
  # Le projet est en `CODE_SIGN_STYLE = Automatic`. Xcode y choisit alors
  # **l'identité la plus récente du chemin de trousseaux** et la confronte au
  # profil QU'IL gère lui-même — lequel porte l'ancien certificat :
  #
  #   Provisioning profile "iOS Team Provisioning Profile: …" doesn't include
  #   signing certificate "Apple Development: Created via API (…)".
  #
  # Autrement dit : plus le certificat Match est correctement installé, plus la
  # signature automatique casse. Les deux rails ne cohabitent pas.
  #
  # Laisser Xcode gagner n'est pas une option sur un Mac piloté en SSH : la clé
  # privée de SON certificat vit dans `login.keychain`, que la session SSH ne
  # peut ni ouvrir ni faire déverrouiller (aucune invite ne peut s'afficher).
  # `codesign` échoue en « Command CodeSign failed », sans jamais nommer le
  # trousseau. Le seul chemin qui tienne est donc : certificat Match dans un
  # trousseau à soi, déverrouillé, ET signature manuelle sur SES profils.
  #
  # Debug seulement : la configuration Release reste au rail `appstore` de
  # `technas_release_ios`, qui la réécrit à chaque build de toute façon.
  def technas_cabler_signature_debug(app_identifier:, extensions: [])
    ([{ identifier: app_identifier, target: "Runner" }] + extensions).each do |cible|
      update_code_signing_settings(
        path: "Runner.xcodeproj",
        targets: [cible[:target]],
        build_configurations: ["Debug"],
        use_automatic_signing: false,
        team_id: ENV["APP_STORE_TEAM_ID"],
        code_sign_identity: "Apple Development",
        profile_name: "match Development #{cible[:identifier]}"
      )
    end
  end

  # 🔴 04/11/2026 — un seul profil par nom sur le Mac : celui que match vient
  # d'installer. L'UUID posé dans `export_options` (3948ad5, 28/10) ne survit
  # pas à gym : `Gym::CodeSigningMapping#merge_profile_mapping` le remplace par
  # le profil du projet Xcode, dont le NOM contient « AppStore » (cas 3.1), et
  # l'export choisit encore le profil par son nom. Le Mac garde ceux des
  # rotations passées, faits pour d'autres certificats de distribution (le
  # compte en a trois du même nom) : exportArchive en prenait un — « Provisioning
  # profile "match AppStore fr.technas.auria.ImageNotification" doesn't include
  # signing certificate » (BeautyGo, Auria, run 41615463827, 03/11/2026). Les
  # homonymes partent ; match les réinstalle s'il en a de nouveau besoin.
  def technas_retirer_les_profils_homonymes(identifiants, type: "appstore")
    gardes = identifiants.map { |id| [ENV["sigh_#{id}_#{type}_profile-name"], ENV["sigh_#{id}_#{type}"]] }
                         .reject { |nom, uuid| nom.to_s.empty? || uuid.to_s.empty? }
                         .to_h
    return if gardes.empty?

    [
      File.expand_path("~/Library/Developer/Xcode/UserData/Provisioning Profiles"),
      File.expand_path("~/Library/MobileDevice/Provisioning Profiles")
    ].each do |dossier|
      Dir.glob(File.join(dossier, "*.mobileprovision")).each do |chemin|
        profil = begin
          FastlaneCore::ProvisioningProfile.parse(chemin)
        rescue StandardError
          next # illisible : pas à nous d'en juger
        end
        garde = gardes[profil["Name"]]
        next if garde.nil? || profil["UUID"] == garde

        File.delete(chemin)
        FastlaneCore::UI.important("Profil homonyme retiré : « #{profil['Name']} » #{profil['UUID']} (gardé : #{garde})")
      end
    end
  end

  # Contrôle l'Info.plist de l'app ARCHIVÉE (pas celui des sources) : c'est ce
  # binaire-là qu'Apple lance. Échoue si le SDK >= 27 et que le cycle de vie
  # UIScene manque — voir scripts/check_ios_uiscene.sh pour le pourquoi.
  #
  # `Fastlane::Actions.lane_context` et `SharedValues` QUALIFIÉS : dans ce
  # module, une constante nue se résout en `TechnasIosHelper::…` (même piège
  # que `UI`, cf. plus bas).
  def technas_verifier_cycle_de_vie_scene!
    archive = Fastlane::Actions.lane_context[Fastlane::Actions::SharedValues::XCODEBUILD_ARCHIVE].to_s
    plists = archive.empty? ? [] : Dir.glob(File.join(archive, 'Products', 'Applications', '*.app', 'Info.plist'))
    if plists.empty?
      FastlaneCore::UI.user_error!(
        "Contrôle UIScene : aucune app dans l'archive (« #{archive} »). " \
        'Sans elle, impossible de prouver que le binaire démarre sur iOS 27 : on ne publie pas.'
      )
    end
    script = File.expand_path('../scripts/check_ios_uiscene.sh', __dir__)
    plists.each do |plist|
      begin
        sh('bash', script, plist)
      rescue StandardError
        FastlaneCore::UI.user_error!(
          "Binaire refusé AVANT publication : #{File.basename(File.dirname(plist))} est compilé " \
          'avec le SDK iOS 27+ sans UIApplicationSceneManifest — il serait tué au lancement ' \
          "sur iOS 27 (refus Apple « crashed on launch », 28/09/2026). Voir #{script}."
        )
      end
    end
  end

  # Coupure d'une tentative d'envoi pendue. Une `Exception`, pas une
  # `StandardError` : les `rescue StandardError` de fastlane (FastlanePty,
  # pilot) l'avaleraient — c'est le choix de `Timeout` pour la même raison.
  class EnvoiTestflightPendu < Exception; end # rubocop:disable Lint/InheritException

  # Minutes laissées à UNE tentative d'envoi sur TestFlight. Un envoi tient en
  # 1 à 3 min (BeautyGo, 17/11/2026 : 107 Mo transférés en 14 s) ; attendre le
  # traitement d'Apple (`skip_waiting: false`, soo_what) en demande davantage.
  # `TECHNAS_ENVOI_TESTFLIGHT_MINUTES` l'emporte.
  def technas_minutes_d_envoi_testflight(skip_waiting)
    Integer(ENV.fetch('TECHNAS_ENVOI_TESTFLIGHT_MINUTES', (skip_waiting ? 20 : 90).to_s))
  end

  # 🔴 17/11/2026 — Apple a répondu « Bad Gateway » à altool (BeautyGo, build
  # client 3618337) ; altool n'a plus rien écrit ni rendu la main, et le job a
  # tenu le Mac 5 h 50, jusqu'à la limite de 6 h de GitHub : build perdu, et
  # chaque build iOS suivant en file derrière lui. Chaque tentative est donc
  # bornée ; une tentative coupée (ses processus tués avec elle) est rejouée.
  # Une erreur FRANCHE d'Apple ne l'est pas : un build déjà envoyé ne se
  # renvoie pas, et le message d'origine reste celui qu'on lit.
  # Test : scripts/test_helper_envoi_testflight.rb.
  def technas_envoyer_sur_testflight(options, minutes:, tentatives: 2, grace: 30)
    tentative = 0
    begin
      tentative += 1
      coupee = false
      technas_borner(minutes * 60, grace: grace, a_la_coupure: -> { coupee = true }) do
        upload_to_testflight(**options)
      end
    rescue StandardError, EnvoiTestflightPendu => e
      raise unless coupee

      if tentative < tentatives
        FastlaneCore::UI.important(
          "Envoi TestFlight sans réponse après #{minutes.round(1)} min (tentative #{tentative}/#{tentatives}) : " \
          'coupé, on recommence.'
        )
        retry
      end
      FastlaneCore::UI.user_error!(
        "Envoi TestFlight sans réponse après #{tentatives} tentatives de #{minutes.round(1)} min : " \
        "abandonné pour rendre le Mac aux builds suivants. Dernier état : #{e.message}"
      )
    end
  end

  # Exécute le bloc ; au-delà de `secondes`, tue les processus qu'il a lancés
  # (le PTY de fastlane attend altool dans un `ensure` : sans ça, rien ne rend
  # la main), puis, après `grace` secondes, interrompt le bloc lui-même (une
  # attente en Ruby n'a pas d'enfant à tuer).
  def technas_borner(secondes, grace:, a_la_coupure:)
    principal = Thread.current
    verrou = Mutex.new
    fini = false
    veilleur = Thread.new do
      sleep secondes
      next if verrou.synchronize { fini }

      a_la_coupure.call
      technas_arreter_les_descendants
      (grace * 10).to_i.times do
        break if verrou.synchronize { fini }

        sleep 0.1
      end
      verrou.synchronize do
        principal.raise(EnvoiTestflightPendu, "sans réponse après #{secondes.round} s") unless fini
      end
    end
    yield
  ensure
    Thread.handle_interrupt(Exception => :never) do
      verrou.synchronize { fini = true }
      veilleur&.kill
    end
  end

  # TERM puis, cinq secondes plus tard, KILL à tous les descendants de ce
  # processus (altool est lancé par un shell, lui-même lancé par fastlane).
  # Jamais un `pkill altool` : le Mac sert à d'autres produits.
  def technas_arreter_les_descendants
    descendants = lambda do
      enfants = Hash.new { |h, k| h[k] = [] }
      `ps -Ao pid=,ppid=`.each_line do |ligne|
        pid, ppid = ligne.split.map(&:to_i)
        enfants[ppid] << pid
      end
      tous = []
      a_voir = [Process.pid]
      until a_voir.empty?
        enfants[a_voir.shift].each do |pid|
          tous << pid
          a_voir << pid
        end
      end
      tous
    end
    %w[TERM KILL].each_with_index do |signal, i|
      sleep 5 if i.positive?
      descendants.call.each do |pid|
        Process.kill(signal, pid)
      rescue Errno::ESRCH, Errno::EPERM
        nil
      end
    end
  end

  # extensions: optional list of embedded app-extension targets, e.g.
  #   [{ identifier: 'fr.technas.beautygo.app.ImageNotification', target: 'ImageNotification' }]
  # Each gets: version stamped in <target>/Info.plist, its own Match appstore
  # profile fetched + wired on its Xcode target, and an explicit entry in the
  # export provisioningProfiles mapping. Default [] keeps single-target apps
  # (éclat, …) on the exact previous behaviour.
  # upload: false construit et signe SANS publier sur TestFlight — sert aux
  # vérifications de chaîne CI (lane `build_only`) qui ne doivent rien diffuser
  # aux testeurs. Défaut true : comportement inchangé pour tous les produits.
  # `scheme` / `configuration` : une seconde app bâtie depuis le même projet Xcode
  # (l'app Auria de BeautyGo : schéma `auria`, configuration `Release-auria`). Par
  # défaut, `Runner` et `Release`, comme avant.
  def technas_release_ios(app_identifier:, app_name: 'App', match_readonly: true, skip_waiting: true, extensions: [], upload: true,
                          scheme: "Runner", configuration: "Release")
    technas_update_version(extra_plists: extensions.map { |e| "#{e[:target]}/Info.plist" })
    setup_ci(force: true)

    api_key = technas_cle_app_store_connect

    # clean install REQUIS : les runners Mac sont PARTAGÉS entre produits
    # (BeautyGo, éclat…). Réutiliser un Pods/ chaud y mélange les pods d'un autre
    # produit (vu : flutter_facebook_auth + Flutter.xcframework 3.16.1 périmé
    # tirés dans le link éclat → ARCHIVE FAILED). Le clean garantit un état pods
    # propre par build. (Tenté de l'enlever pour le cache 2026-06-02 → cassé le
    # build, re-mis. Le vrai cache Android/iOS passe par une isolation
    # per-produit du DerivedData/Pods, pas par la suppression du clean.)
    cocoapods(clean_install: true, podfile: "./Podfile")

    # MATCH_FORCE_REFRESH=true bypasses readonly + forces Match to re-sync the
    # App ID capabilities with what is in Runner.entitlements, regenerating the
    # provisioning profile and pushing it back to the match repo. Use this once
    # whenever an entitlement is added/removed in Xcode (e.g. Associated
    # Domains for Universal Links) — leave it off in steady state to avoid
    # rotating profiles on every release.
    force_refresh = ENV["MATCH_FORCE_REFRESH"].to_s.downcase == "true"
    all_identifiers = ([app_identifier] + extensions.map { |e| e[:identifier] }).flatten
    match(
      type: "appstore",
      readonly: force_refresh ? false : match_readonly,
      force: force_refresh,
      force_for_new_devices: force_refresh,
      api_key: api_key,
      git_url: ENV["MATCH_GIT_URL"],
      app_identifier: all_identifiers
    )
    technas_retirer_les_profils_homonymes(all_identifiers)

    team_id = ENV["sigh_#{app_identifier}_appstore_team-id"]
    keychain_path = "#{ENV['HOME']}/Library/Keychains/fastlane_tmp_keychain-db"

    # 🔴 08/09/2026 — `security list-keychains -d user -s` REMPLACE la liste
    # entière. Cette ligne la réduisait au seul trousseau jetable de Fastlane :
    # `login.keychain` en sortait, Xcode perdait l'accès à ses identifiants, et
    # le compte Apple enregistré dans Xcode a fini par disparaître du Mac
    # (`IDEAccountFrameworkStore` absent). Sur un runner jetable c'est sans
    # conséquence ; sur une machine de travail, ça coûte le compte.
    #
    # On AJOUTE donc, et on restaure l'état d'origine quoi qu'il arrive.
    liste_dorigine = `security list-keychains -d user`.scan(/"([^"]+)"/).flatten
    defaut_dorigine = `security default-keychain -d user`[/"([^"]+)"/, 1]
    restaurer_les_trousseaux = lambda do
      unless liste_dorigine.empty?
        sh("security list-keychains -d user -s #{liste_dorigine.map { |k| "'#{k}'" }.join(' ')}")
      end
      sh("security default-keychain -s '#{defaut_dorigine}'") if defaut_dorigine
    end

    # 🔴 08/09/2026, correction d'une correction. J'avais remplacé ce
    # `-s '<jetable>'` par un AJOUT à la liste existante, pour ne pas sortir
    # `login` de sa propre liste de recherche. Ça a CASSÉ la signature CI :
    # sur un Mac de build qui est aussi une machine de travail, `login` et
    # `bg-build` sont VERROUILLÉS, `SecItemCopyMatching` échoue en les
    # parcourant, et fastlane conclut « There are no local code signing
    # identities found » (run 34175735571, exit 65).
    #
    # On remplace donc de nouveau — c'est ce qui rend le build déterministe,
    # il ne voit QUE le trousseau jetable qu'on vient de remplir. Ce qui
    # manquait n'était pas l'ajout, c'était la RESTAURATION : elle vit
    # maintenant dans le `ensure` de la méthode, et c'est elle qui répare le
    # dégât d'origine (`login` sorti de sa liste, compte Xcode perdu).
    sh("security list-keychains -d user -s '#{keychain_path}'")
    sh("security default-keychain -s '#{keychain_path}'")

    signable_targets = [{ identifier: app_identifier, target: "Runner" }] + extensions
    export_profiles = {}
    signable_targets.each do |t|
      profile_path = ENV["sigh_#{t[:identifier]}_appstore_profile-path"]
      profile_name = ENV["sigh_#{t[:identifier]}_appstore_profile-name"]

      if profile_path
        update_project_provisioning(
          xcodeproj: "Runner.xcodeproj",
          profile: profile_path,
          target_filter: t[:target],
          build_configuration: configuration
        )
      end

      if profile_name
        update_code_signing_settings(
          use_automatic_signing: false,
          path: "Runner.xcodeproj",
          team_id: team_id,
          profile_name: profile_name,
          code_sign_identity: "Apple Distribution",
          targets: [t[:target]],
          **(configuration == "Release" ? {} : { build_configurations: [configuration] })
        )
        # 🔴 28/10/2026 — l'export désigne le profil par son UUID (celui que
        # match vient d'installer), plus par son nom. Après un
        # MATCH_FORCE_REFRESH, le Mac garde l'ancien profil du MÊME nom, fait
        # pour un autre certificat de distribution (le compte en a trois du
        # même nom) : `exportArchive` le prenait et refusait l'archive —
        # « Provisioning profile "match AppStore fr.technas.auria" doesn't
        # include signing certificate » (BeautyGo, run 40527877509). Apple
        # accepte un nom OU un UUID dans `provisioningProfiles`.
        export_profiles[t[:identifier]] =
          ENV["sigh_#{t[:identifier]}_appstore"].to_s.empty? ? profile_name : ENV["sigh_#{t[:identifier]}_appstore"]
      end
    end

    build_options = {
      workspace: "Runner.xcworkspace",
      scheme: scheme,
      configuration: configuration,
      export_method: "app-store",
      disable_xcpretty: true,
      xcargs: "DEVELOPMENT_TEAM=#{team_id} OTHER_CODE_SIGN_FLAGS='--keychain #{keychain_path}'"
    }
    # Explicit mapping: with an embedded extension, gym's auto-detection must
    # not guess — each bundle id exports with its own Match appstore profile.
    build_options[:export_options] = { provisioningProfiles: export_profiles } unless export_profiles.empty?
    build_app(**build_options)

    # 🔴 29/09/2026 — AVANT toute publication (et même en build_only) : un
    # binaire SDK iOS >= 27 sans UIApplicationSceneManifest est TUÉ au lancement
    # sur iOS 27. BeautyGo 1.7.105 / Pro 1.7.84 sont partis ainsi sur TestFlight
    # puis en vérification, refusés « crashed on launch ».
    technas_verifier_cycle_de_vie_scene!

    unless upload
      # `FastlaneCore::UI` qualifié, jamais `UI` nu : la constante est résolue
      # lexicalement en `TechnasIosHelper::UI` → NameError. Même piège que dans
      # TechnasAndroidHelper, où il est documenté depuis longtemps.
      FastlaneCore::UI.important("upload: false — build signé, publication TestFlight sautée.")
      return
    end

    # Borné, jamais `upload_to_testflight` nu : voir technas_envoyer_sur_testflight.
    technas_envoyer_sur_testflight(
      {
        api_key: api_key,
        skip_waiting_for_build_processing: skip_waiting,
        notify_external_testers: false,
        beta_app_review_info: {
          contact_email: (ENV["APP_STORE_CONTACT_EMAIL"].to_s.strip.empty? ? "contact@technas.fr" : ENV["APP_STORE_CONTACT_EMAIL"].to_s.strip),
          contact_first_name: (ENV["APP_STORE_CONTACT_FIRST_NAME"].to_s.strip.empty? ? app_name : ENV["APP_STORE_CONTACT_FIRST_NAME"].to_s.strip),
          contact_last_name: (ENV["APP_STORE_CONTACT_LAST_NAME"].to_s.strip.empty? ? "Team" : ENV["APP_STORE_CONTACT_LAST_NAME"].to_s.strip),
          contact_phone: (ENV["APP_STORE_CONTACT_PHONE"].to_s.strip.empty? ? "+33 422490105" : ENV["APP_STORE_CONTACT_PHONE"].to_s.strip),
          notes: (ENV["APP_STORE_REVIEW_NOTES"].to_s.strip.empty? ? "Build automatique pour #{app_name}" : ENV["APP_STORE_REVIEW_NOTES"].to_s.strip)
        },
        team_id: ENV["APP_STORE_TEAM_ID"]
      },
      minutes: technas_minutes_d_envoi_testflight(skip_waiting)
    )
  ensure
    # 🔴 Restaurer la liste de trousseaux QUOI QU'IL ARRIVE — y compris sur le
    # `return` anticipé d'`upload: false` et sur une exception de `build_app`.
    # Sans ça la machine reste avec le seul trousseau jetable dans sa liste de
    # recherche : Xcode perd l'accès à ses identifiants, et le compte Apple
    # enregistré finit par disparaître du Mac (constaté le 08/09/2026 —
    # `IDEAccountFrameworkStore` vidé, « No Accounts » à chaque build).
    #
    # `&.call` : sur une exception levée AVANT la définition du lambda, la
    # variable locale existe mais vaut nil.
    restaurer_les_trousseaux&.call
  end
end
