#!/usr/bin/env ruby
# encoding: utf-8

=begin
  Unit tests for TomCruncher (/tom Top of Mind engine) and Septober P0-P4 UI
  readability helpers. Verifies selection logic (P0 + 24/48/72h), Gemini REST
  parsing & hydration, anti-hallucination ID filtering, safety net for omitted
  todos, explicit 'error, gemini broken' fallback, inline self-link hydration,
  and strict Ruby 1.9.3 compatibility across all new/modified Classic Rails files.
=end

require 'minitest/autorun'
require 'json'
require 'erb'
require 'cgi'
require 'date'
require 'time'

class String
  def html_safe; self; end unless method_defined?(:html_safe)
  def blank?; strip.empty?; end unless method_defined?(:blank?)
  def present?; !blank?; end unless method_defined?(:present?)
  def presence; blank? ? nil : self; end unless method_defined?(:presence)
end

class NilClass
  def blank?; true; end unless method_defined?(:blank?)
  def present?; false; end unless method_defined?(:present?)
  def presence; nil; end unless method_defined?(:presence)
  def try(*_args); nil; end unless method_defined?(:try)
end

class Object
  def try(method_name, *args)
    respond_to?(method_name) ? send(method_name, *args) : nil
  end unless method_defined?(:try)
end

require_relative '../lib/tom_cruncher'
require_relative '../app/helpers/todos_helper'

class TestTomCruncher < Minitest::Test
  Proj = Struct.new(:name, :color)
  Usr  = Struct.new(:username, :is_agent, :agent_icon, :agent_host) do
    def agent?; !!is_agent; end
    def resolved_agent_icon; agent_icon || '🤖'; end
  end
  Tag  = Struct.new(:id, :name)
  Todo = Struct.new(:id, :name, :description, :priority, :due, :active, :where, :url, :project, :user, :tags, :created_at, :updated_at) do
    def done?; !active; end
    def overdue?; due && due.to_date < Date.today; end
  end

  class HelperHost
    include TodosHelper
    def content_tag(tag, content, opts = {})
      attrs = opts.map { |k, v| " #{k}=\"#{v}\"" }.join
      "<#{tag}#{attrs}>#{content}</#{tag}>"
    end
    def link_to(body, url, opts = {})
      attrs = opts.map { |k, v| " #{k}=\"#{v}\"" }.join
      "<a href=\"#{url}\"#{attrs}>#{body}</a>"
    end
    def todo_path(t); "/todos/#{t.id}"; end
  end

  def setup
    @now = Time.now
    @proj = Proj.new('personal', 'orange')
    @ricc = Usr.new('palladius', false, nil, 'derek')
    @kory = Usr.new('palladius.korybantes', true, '⚡', 'cloudrun')
    @host = HelperHost.new

    @t_p0_old   = Todo.new(281, 'Volo Dublino', 'Check-in Ryanair', 5, Date.today, true, 'Dublin', nil, @proj, @ricc, [], @now - 10 * 86400, @now - 3600)
    @t_recent   = Todo.new(282, 'Kit piscina Dublino', '[Korybantes::Brunella] Costume e cuffia. Co-authored-by: Korybantes::Brunella <a@b.c>', 4, Date.today + 7, true, 'Dublino', nil, @proj, @kory, [], @now - 12 * 3600, @now - 12 * 3600)
    @t_done_p0  = Todo.new(283, 'Done P0', 'Already done', 5, Date.today, false, nil, nil, @proj, @ricc, [], @now - 2 * 3600, @now - 1 * 3600)
    @t_old_low  = Todo.new(284, 'Old backlog', 'Not P0 and not recent', 1, Date.today + 30, true, nil, nil, @proj, @ricc, [], @now - 20 * 86400, @now - 20 * 86400)
  end

  def test_selects_active_p0_and_recent_only
    sel = TomCruncher.select_todos([@t_p0_old, @t_recent, @t_done_p0, @t_old_low], :hours => 48, :now => @now)
    ids = sel[:todos].map(&:id)
    assert_equal [281, 282], ids
    assert_equal [:p0], sel[:reasons][281]
    assert_equal [:recent], sel[:reasons][282]
  end

  def test_returns_error_gemini_broken_when_unconfigured
    res = TomCruncher.crunch([@t_p0_old], :api_key => '', :skip_metadata => true)
    assert_equal false, res[:ok]
    assert_includes res[:error], 'error, gemini broken'
  end

  def test_crunch_hydrates_clusters_self_links_and_safety_net
    fake_json = {
      'headline' => 'Dublino priorità assoluta',
      'intro_italiano' => 'Focus su Dublino ([#281]).',
      'grouping_strategy' => 'Per viaggio',
      'clusters' => [
        {
          'emoji' => '✈️',
          'title' => 'Viaggio Dublino',
          'priority_tone' => 'normal',
          'narrative_italiano' => 'Chiudi subito ([#281]).',
          'items' => [
            { 'id' => 281, 'why_now' => 'Scade oggi' },
            { 'id' => 9999, 'why_now' => 'Hallucinated ID must be dropped' }
          ]
        }
      ],
      'closing_italiano' => 'Parti da ([#281]).'
    }
    fake_requester = lambda do |_url, _payload, _headers|
      {
        :ok => true,
        :http_code => 200,
        :json => { 'candidates' => [{ 'content' => { 'parts' => [{ 'text' => JSON.generate(fake_json) }] } }] }
      }
    end

    res = TomCruncher.crunch([@t_p0_old, @t_recent], :api_key => 'fake-key', :http_requester => fake_requester)
    assert_equal true, res[:ok]
    assert_equal 2, res[:clusters].size, 'Must include safety-net cluster for omitted todo #282'
    first = res[:clusters][0]
    assert_equal 'critical', first[:priority_tone], 'Cluster containing P0 must auto-elevate to critical'
    assert_equal [281], first[:items].map { |i| i[:id] }, 'Hallucinated ID 9999 must be dropped'
    assert_equal '/todos/281', first[:items][0][:href]
    assert_equal [282], res[:clusters][1][:items].map { |i| i[:id] }
  end

  def test_render_tom_prose_strips_parentheses_and_creates_self_links
    html = @host.render_tom_prose('Controlla subito ([#281]) e poi [#282].', { 281 => @t_p0_old, 282 => @t_recent })
    assert_includes html, 'href="/todos/281"'
    assert_includes html, 'href="/todos/282"'
    assert_includes html, 'gp-p0'
    assert_includes html, 'gp-p1'
    refute_includes html, '(<a', 'Outer parentheses around ([#281]) must be stripped'
  end

  def test_google_priority_colors_p0_red_p1_orange_p2_yellow_p3_p4_green
    assert_equal '#ef4444', @host.google_priority_meta(5)[:color]
    assert_equal '#f97316', @host.google_priority_meta(4)[:color]
    assert_equal '#eab308', @host.google_priority_meta(3)[:color]
    assert_equal '#22c55e', @host.google_priority_meta(2)[:color]
    assert_equal '#10b981', @host.google_priority_meta(1)[:color]

    pill = @host.render_google_priority_pill(5)
    assert_includes pill, 'gp-pill gp-p0'
    assert_includes pill, '>P0<'
  end

  def test_clean_index_description_strips_co_authored_by_and_agent_prefix
    cleaned = @host.clean_todo_index_description(@t_recent)
    assert_equal 'Costume e cuffia.', cleaned
    info = @host.extract_subagent_info(@t_recent)
    assert_equal 'Korybantes · Brunella', info[:label]
  end

  def test_ruby19_compatibility_across_all_tom_and_ui_files
    files = [
      'lib/tom_cruncher.rb',
      'app/controllers/tom_controller.rb',
      'app/helpers/todos_helper.rb',
      'app/helpers/tags_helper.rb',
      'app/views/tom/index.html.erb',
      'app/views/layouts/_header.html.erb',
      'app/views/todos/index.html.erb',
      'app/views/todos/_tr_line.html.erb',
      'app/views/todos/_oneline_create.html.erb',
      'app/views/projects/_upright_links.html.erb',
      'app/views/projects/_upleft_links.html.erb',
      'app/views/layouts/_upright_agents.html.erb'
    ]
    files.each do |rel|
      src = File.read(File.expand_path("../#{rel}", __dir__), :encoding => 'utf-8')
      refute_includes src, '&.', "#{rel} must not use &. for Ruby 1.9.3 compatibility"
    end
  end
  def test_gemini_4_hydrogen_falls_back_to_gemini_3_8_flash
    assert_equal 'gemini-4-hydrogen', TomCruncher::DEFAULT_MODEL
    assert_equal 'gemini-3.8-flash', TomCruncher::FALLBACK_MODEL

    called_urls = []
    fake_json = {
      'headline' => 'Fallback 3.8 riuscito',
      'intro_italiano' => 'Priorità ([#281]).',
      'grouping_strategy' => 'Per viaggio',
      'clusters' => [
        {
          'emoji' => '✈️',
          'title' => 'Dublino',
          'priority_tone' => 'critical',
          'narrative_italiano' => 'Fai check-in ([#281]).',
          'items' => [{ 'id' => 281, 'why_now' => 'Oggi' }]
        }
      ],
      'closing_italiano' => 'Vai ([#281]).'
    }
    fake_requester = lambda do |url, _payload, _headers|
      called_urls << url
      if url.include?('gemini-4-hydrogen')
        { :ok => false, :http_code => 503, :error => 'HTTP 503: overloaded' }
      else
        {
          :ok => true,
          :http_code => 200,
          :json => { 'candidates' => [{ 'content' => { 'parts' => [{ 'text' => JSON.generate(fake_json) }] } }] }
        }
      end
    end

    res = TomCruncher.crunch([@t_p0_old], :api_key => 'fake-key', :http_requester => fake_requester)
    assert_equal true, res[:ok]
    assert_equal 'gemini-3.8-flash', res[:model]
    assert_equal 2, called_urls.size
    assert_includes called_urls[0], 'gemini-4-hydrogen'
    assert_includes called_urls[1], 'gemini-3.8-flash'
  end

end
