# frozen_string_literal: true

=begin
  TomController (Rails 8 / septober_v8) — /tom ("Top of Mind") endpoint.
  Shares the root lib/tom_cruncher.rb engine so Classic Rails 3 and Rails 8 stay
  100% consistent.
=end

require File.expand_path("../../../lib/tom_cruncher", __dir__)

class TomController < ApplicationController
  before_action :login_required

  CACHE_TTL_SECONDS = 300
  @@tom_cache = {}

  def index
    @hours = TomCruncher.normalize_hours(params[:hours] || TomCruncher::DEFAULT_HOURS)
    allowed_ids = current_user.respond_to?(:family_user_ids) ? current_user.family_user_ids : [current_user.id]

    active_todos = Todo.includes(:project, :user, :tags)
                       .where(user_id: allowed_ids, active: true)
                       .order(priority: :desc, updated_at: :desc)
                       .limit(150)
                       .to_a

    selection = TomCruncher.select_todos(active_todos, hours: @hours)
    @p0_todos     = selection[:p0_todos]
    @recent_todos = selection[:recent_todos]
    @tom_todos    = selection[:todos]
    @tom_reasons  = selection[:reasons]

    cache_key = "v8:u#{current_user.id}:h#{@hours}:#{@tom_todos.map { |t| "#{t.id}:#{t.priority}:#{t.updated_at.to_i}" }.join(',')}"
    force_refresh = (params[:refresh].to_s == "1" || params[:refresh].to_s == "true")
    cached = @@tom_cache[cache_key]

    if !force_refresh && cached && (Time.now - cached[:stored_at]) < CACHE_TTL_SECONDS
      @crunch = cached[:result]
      @generated_at = cached[:stored_at]
      @from_cache = true
    else
      @crunch = TomCruncher.crunch(@tom_todos, hours: @hours, reasons: @tom_reasons)
      @generated_at = Time.now
      @from_cache = false
      @@tom_cache[cache_key] = { stored_at: @generated_at, result: @crunch } if @crunch[:ok]
    end

    respond_to do |format|
      format.html
      format.json do
        render json: {
          hours: @hours,
          generated_at: @generated_at.iso8601,
          from_cache: @from_cache,
          counts: { p0: @p0_todos.size, recent: @recent_todos.size, total: @tom_todos.size },
          crunch: @crunch.reject { |k, _| k == :todos_by_id },
          todos: @tom_todos.map { |t| TomCruncher.serialize_todo_for_llm(t, @tom_reasons[t.id]) }
        }
      end
    end
  end
end
