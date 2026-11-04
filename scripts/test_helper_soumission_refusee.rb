# Test de la reprise d'une soumission refusée dans
# TechnasIosHelper#technas_soumettre_pour_verification, sans fastlane ni réseau.
# Lancer : ruby scripts/test_helper_soumission_refusee.rb
#
# `deliver` et l'API App Store Connect (`technas_asc`) sont simulés. Ce qu'on
# teste : avec une soumission `UNRESOLVED_ISSUES` ouverte, le refus « already
# in progress » de deliver devient un renvoi de CETTE soumission (éléments
# refusés résolus, puis `submitted: true`) ; sans elle, ou sur une autre
# erreur, rien ne change.
require 'fileutils'
require 'tmpdir'

module FastlaneCore
  class Interface
    class FastlaneError < StandardError; end
  end

  module UI
    def self.user_error!(message)
      raise FastlaneCore::Interface::FastlaneError, message
    end

    def self.message(_texte); end

    def self.important(_texte); end
  end
end

require_relative '../fastlane/TechnasIosHelper'

DEJA_OUVERTE = 'Cannot submit for review - A review submission is already in progress'.freeze

class Lane
  include TechnasIosHelper

  attr_reader :patches, :deliver_appele

  def initialize(refusee:, erreur_deliver: nil, version_de_la_soumission: '1.7.117', lecture_en_panne: false)
    @refusee = refusee
    @erreur_deliver = erreur_deliver
    @version_de_la_soumission = version_de_la_soumission
    @lecture_en_panne = lecture_en_panne
    @patches = []
  end

  def technas_cle_app_store_connect
    {}
  end

  def deliver(**_options)
    @deliver_appele = true
    raise FastlaneCore::Interface::FastlaneError, @erreur_deliver if @erreur_deliver
  end

  def technas_asc(methode, chemin, corps = nil)
    if methode == :patch
      @patches << [chemin, corps]
      return { 'data' => { 'attributes' => { 'state' => 'WAITING_FOR_REVIEW' } } }
    end
    raise FastlaneCore::Interface::FastlaneError, 'App Store Connect GET : 500' if @lecture_en_panne

    case chemin
    when %r{\A/v1/apps\?}
      { 'data' => [{ 'id' => 'APP', 'attributes' => { 'bundleId' => 'fr.technas.auria' } }] }
    when %r{\A/v1/reviewSubmissions\?}
      { 'data' => @refusee ? [{ 'id' => 'SOUM', 'attributes' => { 'state' => 'UNRESOLVED_ISSUES' } }] : [] }
    when %r{\A/v1/reviewSubmissions/SOUM/items}
      {
        'data' => [
          { 'id' => 'ITEM-VERSION', 'attributes' => { 'state' => 'REJECTED' } },
          { 'id' => 'ITEM-ACHAT', 'attributes' => { 'state' => 'READY_FOR_REVIEW' } }
        ],
        'included' => [
          { 'type' => 'appStoreVersions', 'id' => 'VER', 'attributes' => { 'versionString' => @version_de_la_soumission } }
        ]
      }
    when %r{\A/v1/appStoreVersions/VER/build}
      { 'data' => { 'attributes' => { 'version' => '3599149' } } }
    else
      raise "GET inattendu : #{chemin}"
    end
  end
end

echecs = 0
verifier = lambda do |libelle, ok, detail = ''|
  if ok
    puts "  ok  #{libelle}"
  else
    puts "  KO  #{libelle} #{detail}"
    echecs += 1
  end
end

soumettre = lambda do |lane|
  Dir.mktmpdir do |d|
    FileUtils.mkdir_p(File.join(d, 'metadata', 'fr-FR'))
    File.write(File.join(d, 'metadata', 'fr-FR', 'release_notes.txt'), 'Notes.')
    Dir.chdir(d) do
      lane.technas_soumettre_pour_verification(app_identifier: 'fr.technas.auria', version: '1.7.117')
      nil
    rescue FastlaneCore::Interface::FastlaneError => e
      e
    end
  end
end

lane = Lane.new(refusee: true, erreur_deliver: DEJA_OUVERTE)
erreur = soumettre.call(lane)
verifier.call('refusée ouverte + « already in progress » → renvoyée, sans erreur', erreur.nil?, erreur&.message)
verifier.call('seul l\'élément refusé est marqué résolu',
              lane.patches.map(&:first).grep(%r{reviewSubmissionItems}) == ['/v1/reviewSubmissionItems/ITEM-VERSION'] &&
                lane.patches.first[1].dig(:data, :attributes) == { resolved: true },
              lane.patches.inspect)
verifier.call('puis la soumission part (submitted: true), en dernier',
              lane.patches.last == ['/v1/reviewSubmissions/SOUM',
                                    { data: { type: 'reviewSubmissions', id: 'SOUM', attributes: { submitted: true } } }],
              lane.patches.inspect)

lane = Lane.new(refusee: false, erreur_deliver: DEJA_OUVERTE)
erreur = soumettre.call(lane)
verifier.call('sans soumission refusée, l\'erreur de deliver remonte', erreur&.message == DEJA_OUVERTE && lane.patches.empty?)

lane = Lane.new(refusee: true, erreur_deliver: 'Build pas encore traité')
erreur = soumettre.call(lane)
verifier.call('une autre erreur de deliver remonte, rien n\'est renvoyé',
              erreur&.message == 'Build pas encore traité' && lane.patches.empty?)

lane = Lane.new(refusee: true, erreur_deliver: DEJA_OUVERTE, version_de_la_soumission: '1.7.116')
erreur = soumettre.call(lane)
verifier.call('une soumission refusée d\'une AUTRE version n\'est pas renvoyée',
              erreur&.message.to_s.include?('à l\'aveugle') && lane.patches.empty?, erreur&.message)

lane = Lane.new(refusee: true, lecture_en_panne: true, erreur_deliver: DEJA_OUVERTE)
erreur = soumettre.call(lane)
verifier.call('lecture en panne : deliver est appelé comme avant, son erreur remonte',
              lane.deliver_appele && erreur&.message == DEJA_OUVERTE && lane.patches.empty?)

lane = Lane.new(refusee: false)
erreur = soumettre.call(lane)
verifier.call('soumission ordinaire : deliver suffit, aucun PATCH', erreur.nil? && lane.patches.empty?)

if echecs.positive?
  puts "KO — #{echecs} cas en échec"
  exit 1
end
puts 'OK — reprise d\'une soumission refusée : 8 vérifications'
