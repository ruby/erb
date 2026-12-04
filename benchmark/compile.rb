# frozen_string_literal: true

# Benchmarks ERB::Compiler#compile for the default and '-' trim modes.
#
# Run it on the baseline first, then on your branch, to compare:
#
#   git checkout master && ruby -Ilib benchmark/compile.rb
#   git checkout my-branch && ruby -Ilib benchmark/compile.rb
#
# Add --yjit to the ruby command to benchmark with YJIT; YJIT and interpreter
# results are saved separately.

require 'benchmark/ips'
require 'fileutils'
require 'erb'

DATA_DIR = "/tmp/erb-bench"

BRANCH ||= begin
  branch = `git rev-parse --abbrev-ref HEAD`.strip
  branch = `git rev-parse HEAD`.strip if branch == "HEAD"
  branch
end

YJIT = defined?(RubyVM::YJIT) && RubyVM::YJIT.enabled? ? "yjit" : "interp"

ROW = <<~ERB
  <tr class="<%= cycle('odd', 'even') %>">
    <td><%= product.name %></td>
    <td><%= number_to_currency(product.price) %></td>
    <td><%= link_to 'Show', product %> | <%= link_to 'Edit', edit_product_path(product) %></td>
  </tr>
ERB

VIEW = <<~ERB * 40
  <h2><%= section.title %></h2>
  <p>Some static copy that sits between the dynamic bits of the page, as most views have.</p>
  <table>
    <% section.products.each do |product| %>
  #{ROW.gsub(/^/, '  ')}    <% end %>
  </table>
  <%# a comment %>
ERB

VIEW_TRIM = VIEW
  .gsub('<% section.products.each do |product| %>', '<%- section.products.each do |product| -%>')
  .gsub('<% end %>', '<%- end -%>')

TEXT_HEAVY = (("Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod.\n" * 50) +
              "<%= value %>\n") * 20

TAG_DENSE = '<%= x %>' * 4000

def allocations_per_compile(compiler, src)
  compiler.compile(src)
  before = GC.stat(:total_allocated_objects)
  compiler.compile(src)
  GC.stat(:total_allocated_objects) - before
end

def bench(name, src, trim_mode)
  compiler = ERB::Compiler.new(trim_mode)
  label = "#{name} (trim_mode: #{trim_mode.inspect}, #{YJIT})"
  puts "== #{label}: #{allocations_per_compile(compiler, src)} allocations per compile =="
  Benchmark.ips do |x|
    x.report(BRANCH) { compiler.compile(src) }
    FileUtils.mkdir_p(DATA_DIR)
    x.compare!(order: :baseline)
    x.save!(File.join(DATA_DIR, "compile-#{name}-#{trim_mode.inspect}-#{YJIT}.data".tr(' "', '-')))
  end
  puts
end

bench("view", VIEW, nil)
bench("view", VIEW_TRIM, '-')
bench("text heavy", TEXT_HEAVY, nil)
bench("text heavy", TEXT_HEAVY, '-')
bench("tag dense", TAG_DENSE, nil)
bench("tag dense", TAG_DENSE, '-')
