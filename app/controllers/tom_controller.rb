# encoding: utf-8

=begin
  TomController — /tom ("Top of Mind") endpoint for Septober.
  Gathers active P0 todos (priority == 5) and todos created in the last 24-48h,
  crunches them via Gemini (TomCruncher) into a discursive Italian briefing
  with self-links (/todos/:id), and falls back cleanly with 'error, gemini broken'
  if Gemini is unavailable.
=end

require 'tom_cruncher'

class TomController < ApplicationController
  before_filter :login_required

  CACHE_TTL_SECONDS = 300

  @@tom_cache = {}

  def index
    @hours = TomCruncher.normalize_hours(params[:hours] || TomCruncher::DEFAULT_HOURS)
    allowed_ids = current_user.respond_to?(:family_user_ids) ? current_user.family_user_ids : [current_user.id]

    active_todos = Todo.find(
      :all,
      :joins => :project,
      :conditions => { :user_id => allowed_ids, :active => true },
      :order => 'priority DESC, updated_at DESC',
      :limit => 150
    )

    selection = TomCruncher.select_todos(active_todos, :hours => @hours)
    @p0_todos     = selection[:p0_todos]
    @recent_todos = selection[:recent_todos]
    @tom_todos    = selection[:todos]
    @tom_reasons  = selection[:reasons]

    cache_key = build_cache_key(current_user.id, @hours, @tom_todos)
    force_refresh = (params[:refresh].to_s == '1' || params[:refresh].to_s == 'true')
    cached = @@tom_cache[cache_key]

    if !force_refresh && cached && (Time.now - cached[:stored_at]) < CACHE_TTL_SECONDS
      @crunch = cached[:result]
      @generated_at = cached[:stored_at]
      @from_cache = true
    else
      @crunch = TomCruncher.crunch(@tom_todos, :hours => @hours, :reasons => @tom_reasons)
      @generated_at = Time.now
      @from_cache = false
      if @crunch[:ok]
        @@tom_cache[cache_key] = { :stored_at => @generated_at, :result => @crunch }
      end
    end

    respond_to do |format|
      format.html
      format.json do
        render :json => {
          :hours => @hours,
          :generated_at => @generated_at.iso8601,
          :from_cache => @from_cache,
          :counts => {
            :p0 => @p0_todos.size,
            :recent => @recent_todos.size,
            :total => @tom_todos.size
          },
          :crunch => {
            :ok => @crunch[:ok],
            :error => @crunch[:error],
            :provider => @crunch[:provider],
            :model => @crunch[:model],
            :headline => @crunch[:headline],
            :intro_italiano => @crunch[:intro_italiano],
            :grouping_strategy => @crunch[:grouping_strategy],
            :closing_italiano => @crunch[:closing_italiano],
            :clusters => Array(@crunch[:clusters]).map do |cl|
              {
                :emoji => cl[:emoji],
                :title => cl[:title],
                :priority_tone => cl[:priority_tone],
                :narrative_italiano => cl[:narrative_italiano],
                :items => Array(cl[:items]).map { |it| { :id => it[:id], :href => it[:href], :why_now => it[:why_now], :name => it[:todo].name } }
              }
            end
          },
          :todos => @tom_todos.map { |t| TomCruncher.serialize_todo_for_llm(t, @tom_reasons[t.id]) }
        }
      end
    end
  end

  private

  def build_cache_key(user_id, hours, todos)
    sig = todos.map { |t| "#{t.id}:#{t.priority}:#{t.updated_at.to_i rescue 0}" }.join(',')
    "u#{user_id}:h#{hours}:#{sig}"
  end
end
