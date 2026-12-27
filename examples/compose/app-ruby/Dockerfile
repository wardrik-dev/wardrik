FROM ruby:3.4-slim
WORKDIR /app
RUN gem install wardrik --version "~> 0.1"
COPY app.rb ./
USER nobody
CMD ["ruby", "app.rb"]
